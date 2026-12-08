defmodule Mix.Tasks.Holo.Db.Reset do
  @shortdoc "Rebuilds the dev or test database's Hologram schema from nothing, applying the migration draft in dev, and runs the seeds"

  @moduledoc """
  Rebuilds the Hologram part of the dev or test database from nothing: its schema and its seed
  data.

      $ mix holo.db.reset
      $ MIX_ENV=test mix holo.db.reset

  A missing database is created. A present one loses Hologram's two schemas, hologram_data and
  hologram_system, with all their data, and nothing else, so the tables of an Ecto repo sharing
  the database stay. The schema is then built, and the seeds file `app/seeds.exs` runs when the
  project has one.

  ## The dev database

  The dev database is built from the migrations: the finalized ones in `app/migrations/`, then
  the migration draft, `app/migrations/draft.ex`, when there is one. Data made by hand in it gets
  replaced by the seeds. Both apply before the app starts, so code the app runs as it starts finds
  the columns the draft adds. A draft with a question to answer doesn't apply: the task says where
  the question is, then starts the app and runs the seeds without the draft's changes. Answer it,
  then run `mix holo.gen.migration`. When code the app runs as it starts, or the seeds, need what
  the draft adds, they fail first: answer the question, then run the reset again.

  ## The test database

  The test database is built from the data model. Test runs never use the configured test database: each run gets a database of its own (see
  `Hologram.Test.setup/0`). The reset makes the configured one the database for a manual session
  in the test env, like `MIX_ENV=test HOLOGRAM_START=1 iex -S mix`. A test boot doesn't build the
  schema, so run the reset again after a data model change, before the next such session.

  The test env reset also drops what earlier test runs left behind on the server, by name: the
  run databases of the configured database with the copies their runs made for their tests, the
  shadow databases the migration checks named after them, and the shared databases test runs used
  before each run got its own. It skips any database a session is connected to, a copy of a run
  that's still going, a database that a role the configured one can't act as owns, and a database
  whose shadow it skips, and says so.

  The task refuses, changing nothing:

    * when given any argument, `--help` included - `mix help holo.db.reset` shows this text,
    * in every env but dev and test,
    * while another client is connected to the database - stop the app and close psql first,
    * when the database belongs to another app or env, or, in the test env, its migrations
      build it,
    * when the database's encoding isn't UTF8, the one Hologram needs, since a database's encoding
      can't change - point the config at another database,
    * when the database has Hologram schemas but no marker saying which app and env it belongs
      to, and its host isn't localhost, 127.0.0.1 or ::1, since the reset can't tell it from a
      production database then - drop the `hologram_system` and `hologram_data` schemas by hand
      if nothing in them is needed,
    * when objects outside Hologram's schemas depend on them, since dropping the schemas would
      delete those objects too,
    * when the configured database name is longer than PostgreSQL's limit of 63 bytes,
    * in dev, when the app declares entity types and the project doesn't compile
      `app/migrations/`, since the database is built from the migrations there,
    * when an earlier task in the same mix command, like one of an alias, compiled or started
      the app already - the reset runs in a command of its own.

  A seeds file that raises fails the task, with the schema already built. A boot that fails, or
  in dev a finalized migration or the draft that fails to apply, leaves the schemas dropped or
  half built: fix what it names and run the task again.
  """

  use Mix.Task

  alias Hologram.DB
  alias Hologram.DB.Config
  alias Hologram.DB.IndexPlan
  alias Hologram.DB.Reset
  alias Hologram.DB.SchemaReconciler
  alias Hologram.Entity.Model
  alias Hologram.Migration.Loader
  alias Hologram.Migrator
  alias Hologram.Migrator.Dev
  alias Hologram.Reflection

  @seeds_path "app/seeds.exs"

  @doc false
  @impl Mix.Task
  def run(args) do
    refuse_args!(args)

    env = Hologram.env()
    refuse_env!(env)

    refuse_started_app!()

    compile!()
    Mix.Task.run("app.config")

    # After the compile, which loads an umbrella's apps for the root to find its own among.
    otp_app = Reflection.otp_app()

    database_opts = resolve_database_opts!(env)

    if env == :dev do
      refuse_uncompiled_migrations!()
      print("Data made by hand in the dev database gets replaced")
    end

    reset(database_opts, otp_app, env)

    # After the reset, which guards the configured database first, so a refused one drops nothing.
    if env == :test do
      drop_leftovers(database_opts, otp_app)
      build_test_schema()
    end

    # Before the app starts, so a child of the app that reads a column only the draft adds finds it.
    if env == :dev and Model.exists?() do
      build_dev_schema(database_opts[:database])
    end

    # Started after the drop, so the app's own pools don't count as other clients.
    Mix.Task.run("app.start")
    report_build(database_opts[:database], env)

    run_seeds(Path.join(Reflection.otp_app_dir(), @seeds_path))
  end

  @doc false
  # Claims the connected dev database, which the reset left with no Hologram schema, applies the
  # given finalized migrations and draft to it (see Hologram.Migrator.Dev.apply_draft/5), and
  # returns what that returned with the status it stored.
  @spec apply_dev_draft(
          list(%{atom => any}),
          %{atom => any} | nil,
          %{atom => any},
          %{atom => any},
          keyword
        ) :: {Dev.run_result(), Dev.status()}
  def apply_dev_draft(migrations, draft, model, context, opts) do
    Dev.claim!(context)

    result = Dev.apply_draft(migrations, draft, model, context, opts)

    {result, Dev.stored_status()}
  end

  @doc false
  # Says what the finalized migrations and the draft built, from what
  # Hologram.Migrator.Dev.apply_draft/5 returned and the status it left. A database that didn't
  # build is a task error, before the app starts. One the data model is ahead of builds, and the
  # seeds run, but they may need what mix holo.gen.migration adds.
  @spec report_dev_build(Dev.run_result(), Dev.status(), String.t()) :: :ok
  def report_dev_build(result, status, database)
      when result in [:done, :nothing_to_do] and status == :mismatch do
    report_dev_build(result, :in_step, database)

    print(
      "The data model has changes the migrations and the draft don't cover - run " <>
        "mix holo.gen.migration"
    )
  end

  def report_dev_build(:done, _status, database) do
    print(
      ~s(Built the Hologram schema of database "#{database}" from the migrations and the draft)
    )
  end

  def report_dev_build(:nothing_to_do, _status, database) do
    print(~s(Built the Hologram schema of database "#{database}" from the migrations))
  end

  def report_dev_build({:question, path, line}, _status, database) do
    report_dev_build(:nothing_to_do, :in_step, database)
    print("The draft has a question at #{Path.relative_to_cwd(path)}:#{line}, so it didn't apply")
  end

  def report_dev_build({:failed, reason}, _status, database) do
    Mix.raise(
      ~s(building the Hologram schema of database "#{database}" from the migrations and the ) <>
        "draft failed: #{reason}"
    )
  end

  def report_dev_build(result, _status, database) do
    Mix.raise(
      ~s(building the Hologram schema of database "#{database}" from the migrations and the ) <>
        "draft failed: its status is #{inspect(result)}"
    )
  end

  @doc false
  # Runs the seeds file at the given path, when there is one. A seed that raises raises here,
  # with its own stacktrace. Evaluated rather than required, so the code server keeps no record
  # of it and running it again runs it again.
  @spec run_seeds(String.t()) :: :ok
  def run_seeds(path) do
    relative_path = Path.relative_to_cwd(path)

    if File.exists?(path) do
      Code.eval_file(path)
      print("Ran the seeds in #{relative_path}")
    else
      print("No seeds ran - there's no #{relative_path}")
    end
  end

  # On a pool of its own with no boot step, from the directory refuse_uncompiled_migrations!/0
  # checked, and reported before the app starts, so a build that failed fails the task first. The
  # app's boot then finds the database built, and the index plan converged, which the mapping the
  # boot facts put here derives.
  defp build_dev_schema(database) do
    dir = raise_as_task_error(&Loader.migrations_dir!/0)

    {:ok, _apps} = Application.ensure_all_started(:postgrex)
    DB.put_boot_facts()
    {:ok, pid} = DB.start_link(boot: false)

    {result, status} =
      try do
        raise_as_task_error(fn ->
          DB.await_database()

          apply_dev_draft(
            Loader.list!(),
            Loader.draft(),
            Model.current(),
            Migrator.run_context(),
            dir: dir,
            plan: fn -> IndexPlan.plan(DB.mapping()) end
          )
        end)
      after
        Supervisor.stop(pid)
      end

    report_dev_build(result, status, database)
  end

  # A test boot doesn't reconcile, and sync's dispatcher reads the system tables as it starts, so
  # the schema is built before the app starts, through a pool of its own.
  defp build_test_schema do
    if Model.exists?() do
      {:ok, pid} = DB.start_link()

      try do
        DB.await_database()
        SchemaReconciler.reconcile(DB.reconciliation_context())
      after
        Supervisor.stop(pid)
      end
    end
  end

  # The query cache and the index plan read what the Hologram compile writes, which runs only
  # with the flag set, and the app's boot then starts the database, as under mix holo. Mix runs
  # a task once per command and answers :noop when it ran already, so a compile an earlier task
  # ran without the flag would leave the boot reading stale files.
  defp compile! do
    flag_was_set? = System.get_env("HOLOGRAM_START") == "1"
    System.put_env("HOLOGRAM_START", "1")

    if Mix.Task.run("compile") == :noop and not flag_was_set? do
      Mix.raise(
        "mix holo.db.reset runs in a mix command of its own - an earlier task in this one " <>
          "compiled the app without HOLOGRAM_START=1, so Hologram's compile step didn't run"
      )
    end
  end

  defp drop_leftovers(database_opts, otp_app) do
    leftovers = Reset.leftovers(otp_app, database_opts[:database])

    fn -> Reset.drop_leftovers!(database_opts, :test, leftovers) end
    |> raise_as_task_error()
    |> report_sweep(database_opts[:user])
  end

  defp print(output) do
    # credo:disable-for-next-line Credo.Check.Refactor.IoPuts
    IO.puts(output)
  end

  # Only the reset's errors become a task error, while a seed's keeps its stacktrace.
  # Exception.message/1, since Postgrex.Error keeps its detail in :postgres.
  defp raise_as_task_error(fun) do
    fun.()
  rescue
    error in [
      DBConnection.ConnectionError,
      Hologram.CompileError,
      Postgrex.Error,
      RuntimeError
    ] ->
      error
      |> Exception.message()
      |> Mix.raise()
  end

  # Mix hands a task's --help to the task itself, so a reset that ignored its arguments would
  # delete the data of someone who only asked what it does.
  defp refuse_args!([]), do: :ok

  defp refuse_args!(args) do
    Mix.raise(
      "mix holo.db.reset takes no arguments - it got #{inspect(args)} - " <>
        "mix help holo.db.reset shows what it does"
    )
  end

  defp refuse_env!(env) when env in [:dev, :test], do: :ok

  defp refuse_env!(env) do
    Mix.raise(
      "mix holo.db.reset runs in the dev and test envs only - the current env is #{inspect(env)}"
    )
  end

  # A dev project with entity types that doesn't compile app/migrations/, or whose draft is in
  # another app's directory, gets the loader's error before the drop, since its database couldn't
  # be built from the migrations and the draft after it.
  defp refuse_uncompiled_migrations! do
    if Model.exists?() do
      dir = raise_as_task_error(&Loader.migrations_dir!/0)
      raise_as_task_error(&Loader.validate_project_draft_in_app!/0)
      refuse_draft_files!(Loader.draft(), dir)
    end
  end

  @doc false
  # Before the drop, so a draft file that needs a hand first, like one a finalize moved aside,
  # refuses with the database as it was (see Hologram.Migrator.Dev.check_draft_files/2).
  @spec refuse_draft_files!(%{atom => any} | nil, String.t()) :: :ok
  def refuse_draft_files!(draft, dir) do
    case Dev.check_draft_files(draft, dir: dir) do
      :ok -> :ok
      {:failed, reason} -> Mix.raise(reason)
    end
  end

  # Mix runs app.start once per command too, so an app an earlier task started would keep
  # running, its connections counting as other clients, and no boot would build the schema. The
  # check looks for Hologram, which the app starts first, since an umbrella root can't name its
  # app before the compile, and it comes before the start flag is set, so a refusal in a running
  # app's IEx session leaves Hologram there as it was.
  defp refuse_started_app! do
    if List.keymember?(Application.started_applications(), :hologram, 0) do
      Mix.raise(
        "mix holo.db.reset runs in a mix command of its own - an earlier task in this one " <>
          "started the app already, and the reset has to run before the app starts"
      )
    end
  end

  # In dev, build_dev_schema/1 reported the build already.
  defp report_build(database, env) do
    cond do
      not Model.exists?() ->
        print("The app declares no entity types - no Hologram schema to build")

      env == :dev ->
        :ok

      true ->
        print(~s(Built the Hologram schema of database "#{database}"))
    end
  end

  defp report_reset(:created, database), do: print(~s(Created database "#{database}"))

  defp report_reset(:dropped, database) do
    print(~s(Dropped the Hologram schemas of database "#{database}"))
  end

  defp report_reset(:empty, database) do
    print(~s(Database "#{database}" has no Hologram schemas - nothing to drop))
  end

  defp report_sweep(%{dropped: dropped, skipped: skipped}, user) do
    Enum.each(dropped, &print(~s(Dropped leftover test database "#{&1}")))

    Enum.each(skipped, fn
      {database, :in_use} ->
        print(
          ~s(Skipped leftover test database "#{database}" - a session is connected to it or to ) <>
            "the database of its test run"
        )

      {database, :not_owner} ->
        print(
          ~s(Skipped leftover test database "#{database}" - user "#{user}" can't drop it, ) <>
            "since another role owns it"
        )

      {database, :shadow_kept} ->
        print(
          ~s(Skipped leftover test database "#{database}" - its shadow database was skipped, ) <>
            "and a later reset finds the shadow through it"
        )
    end)
  end

  defp reset(database_opts, otp_app, env) do
    fn -> Reset.reset!(database_opts, otp_app, env) end
    |> raise_as_task_error()
    |> report_reset(database_opts[:database])
  end

  # A config the resolve can't complete is the user's to fix, so it's a task error too.
  defp resolve_database_opts!(env) do
    :hologram
    |> Application.get_env(:database, [])
    |> Config.resolve!(env)
  rescue
    error in ArgumentError ->
      error
      |> Exception.message()
      |> Mix.raise()
  end
end
