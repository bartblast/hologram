defmodule Mix.Tasks.Holo.Db.Migrate do
  @shortdoc "Applies new migrations to the dev database, writes the data model's changes into the migration draft and applies it"

  @moduledoc """
  Writes what changed in the data model into the migration draft, `app/migrations/draft.ex`,
  and applies the draft to the dev database.

      $ mix holo.db.migrate

  Migrations are modules in the project's `app/migrations/` directory, compiled with the
  app - the task refuses to run when the project does not compile that directory. The finalized
  migrations are the numbered files there, the history production runs. The draft holds the
  changes in progress on top of them, and the task keeps amending it while they're in progress:
  each run appends what the data model changed since the last one, below what the draft already
  holds, comments and hand-written code included. A new draft's module is named after the
  newest migration's namespace, or `<App>.Migrations` for the first one, where `<App>` is the
  app's root module, and what the task writes is formatted with the project's formatter.

  The task runs in the dev env only, since it applies the draft to the dev database. It runs
  beside a running dev server, which picks up the applied draft, and refuses while another run,
  or the dev server's button, is working on the same database.

  What it does follows the state of the draft and the dev database:

    * the dev database first applies the finalized migrations it hasn't applied yet, as the
      dev server's boot does,
    * a draft with unanswered questions - resolve! lines - gets nothing written: the task lists
      them, and they are answered by editing the draft, writing the ops that express what
      happened and deleting the resolve! line, then running the task again,
    * the draft's ops the dev database hasn't applied yet are applied,
    * the data model's changes the migrations and the draft don't cover yet are appended to the
      draft. When they ask a question, the task lists it and applies nothing more. Otherwise it
      applies them,
    * nothing to do when the migrations and the draft cover the data model and the dev database
      applied them.

  A failure - a draft that fails to compile or to apply, say - keeps the draft as written, and
  the next run picks up where this one stopped. A dev database that ran a draft or migrations
  the code no longer holds, like another branch's draft, or one built from the data model by an
  earlier Hologram version, is rebuilt with `mix holo.db.reset`.

  The draft compiles only in dev and test builds - any other build refuses it, and
  `mix holo.check.migrations` fails on it. When your changes are ready to merge,
  `mix holo.db.finalize` turns the draft into a finalized migration.
  """

  use Mix.Task

  alias Hologram.DB
  alias Hologram.Entity.Model
  alias Hologram.Migration.Loader
  alias Hologram.Migrator
  alias Hologram.Migrator.Dev
  alias Hologram.Reflection

  @doc false
  @impl Mix.Task
  def run(args), do: run_step(args, "holo.db.migrate", &Dev.run/5)

  @doc false
  # Runs the given step (Hologram.Migrator.Dev.run/5 or finalize/5) on the dev database and prints
  # what its result means, for the task of the given name, which the refusals name.
  @spec run_step([String.t()], String.t(), (... -> Dev.finalize_result())) :: :ok
  def run_step(args, task, step) do
    {_parsed, argv} = OptionParser.parse!(args, strict: [])

    if argv != [] do
      Mix.raise("mix #{task} takes no arguments, got: #{Enum.join(argv, " ")}")
    end

    refuse_env!(Hologram.env(), task)

    Mix.Task.run("app.config")

    opts = Dev.app_run_opts()

    model = Model.from_modules(Reflection.list_entities(), Reflection.list_roles())

    model
    |> run_on_dev_database(step, opts)
    |> report(opts[:dir])
  rescue
    # Exception.message/1 rather than the :message field - Postgrex.Error keeps its detail
    # in :postgres and leaves :message nil, which Mix.raise/1 will not take.
    error in [DBConnection.ConnectionError, Hologram.CompileError, Postgrex.Error, RuntimeError] ->
      error
      |> Exception.message()
      |> Mix.raise()
  end

  @doc false
  # Prints what the given result of a generator run or a finalization (see
  # Hologram.Migrator.Dev.run/5 and finalize/5) on the draft in the given directory means, and
  # raises for the results that need fixing first. A run that applied anything touches draft.ex, so
  # a running dev server's watcher passes and reads the dev database's status again.
  @spec report(Dev.finalize_result(), String.t()) :: :ok
  def report({:finalized, path}, dir) do
    print("Finalized the migration draft as #{Path.relative_to_cwd(path)}")

    test_path =
      dir
      |> Dev.migrations_test_dir()
      |> Path.join(Path.basename(path, ".ex") <> "_test.exs")

    if File.exists?(test_path) do
      print("Wrote its starting test file, #{Path.relative_to_cwd(test_path)}")
    end

    :ok
  end

  def report(:no_draft, _dir) do
    print(
      "The migrations cover the data model, and the dev database applied them - there's no " <>
        "migration draft to finalize"
    )
  end

  def report(:done, dir) do
    path = Path.join(dir, "draft.ex")
    File.touch!(path)

    print("Updated #{Path.relative_to_cwd(path)} and applied it to the dev database")
    print_finalize_hint(path)
  end

  def report(:nothing_to_do, dir) do
    print(
      "The migrations and the draft cover the data model, and the dev database applied them - " <>
        "nothing to do"
    )

    dir
    |> Path.join("draft.ex")
    |> print_finalize_hint()
  end

  def report({:question, path, line}, _dir) do
    print("The migration draft has questions to answer:\n#{question_lines(path, line)}")

    print(
      "Write the ops that express what happened, delete the resolve! lines, then run this task again."
    )
  end

  def report({:failed, reason}, _dir) do
    Mix.raise(reason)
  end

  def report(:out_of_step, _dir) do
    Mix.raise("The dev database ran a different draft or migrations - run mix holo.db.reset")
  end

  def report(:rebuild_needed, _dir) do
    Mix.raise("The dev database was built from the data model - run mix holo.db.reset")
  end

  defp print(output) do
    # credo:disable-for-next-line Credo.Check.Refactor.IoPuts
    IO.puts(output)
  end

  defp print_finalize_hint(draft_path) do
    if File.exists?(draft_path) do
      print("When your changes are ready to merge, run mix holo.db.finalize")
    end

    :ok
  end

  # Every question draft.ex holds, at its line, with its kind when the line names it. The run
  # points at the first, which is listed alone when the file can't be read.
  defp question_lines(path, first_line) do
    shown_path = Path.relative_to_cwd(path)

    questions =
      with {:ok, text} <- File.read(path),
           [_question | _questions] = found <- questions(text) do
        found
      else
        _unreadable_or_none -> [{first_line, nil}]
      end

    Enum.map_join(questions, "\n", fn
      {line, nil} -> "  #{shown_path}:#{line}"
      {line, kind} -> "  #{shown_path}:#{line} - #{kind}"
    end)
  end

  # A resolve! call starts its line, with or without parens, whatever the formatter wraps, and its
  # kind is its first argument.
  defp questions(text) do
    text
    |> String.split("\n")
    |> Enum.with_index(1)
    |> Enum.flat_map(fn {line_text, line} ->
      case Regex.run(~r/^\s*resolve!(?:\s|\()\s*(:\w+)?/, line_text) do
        [_call, kind] -> [{line, kind}]
        [_call] -> [{line, nil}]
        nil -> []
      end
    end)
  end

  defp refuse_env!(:dev, _task), do: :ok

  # The test env never applies migrations: each test run builds a database of its own from the
  # data model.
  defp refuse_env!(:test, task) do
    Mix.raise(
      dev_only_message(task) <>
        " In the test env, each test run builds a database of its own from the data model."
    )
  end

  defp refuse_env!(env, task) do
    Mix.raise(
      dev_only_message(task) <>
        " In the #{env} env, the app applies its migrations when it boots."
    )
  end

  defp dev_only_message(task) do
    "mix #{task} runs in the dev env only, since it applies the migration draft to the dev " <>
      "database."
  end

  # On a pool of its own, with no boot step, since a dev server may be running beside it. The
  # claim lets the run work on a dev database no boot prepared yet.
  defp run_on_dev_database(model, step, opts) do
    {:ok, _apps} = Application.ensure_all_started(:postgrex)
    # :ignore when the app runs in this VM already, as in an IEx session, its pool left running.
    started = DB.start_link(boot: false)

    try do
      DB.await_database()

      context = Migrator.run_context()
      Dev.claim!(context)

      step.(Loader.list!(), Loader.draft(), model, context, opts)
    after
      with {:ok, pid} <- started do
        Supervisor.stop(pid)
      end
    end
  end
end
