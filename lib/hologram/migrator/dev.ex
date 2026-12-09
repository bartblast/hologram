defmodule Hologram.Migrator.Dev do
  @moduledoc false

  # The dev database follows the finalized migrations and the migration draft. This module builds
  # it from the finalized migrations at boot and on live reload, tells whether it matches the code,
  # and keeps the answer for the parts of the dev server that ask without a database read of their
  # own. The draft applies only in a generator run (see run/5) and after a reset (see
  # apply_draft/5), never at boot or on reload: the finalized migrations are what production runs
  # at boot.

  require Logger

  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.DB.IndexBuilder
  alias Hologram.DB.IndexPlan
  alias Hologram.DB.Mapper
  alias Hologram.DB.ModelHistory
  alias Hologram.DB.SchemaReconciler
  alias Hologram.Entity.Model
  alias Hologram.Migration
  alias Hologram.Migration.Compactor
  alias Hologram.Migration.DraftFills
  alias Hologram.Migration.Generator
  alias Hologram.Migration.HistoryCheck
  alias Hologram.Migration.Loader
  alias Hologram.Migration.Renderer
  alias Hologram.Migration.RowEffects
  alias Hologram.Migration.Value
  alias Hologram.Migrator
  alias Hologram.Reflection
  alias Mix.Tasks.Format

  # Fixed application-defined key a generator run holds on a session of its own for as long as it
  # runs, so two runs on one dev database - mix holo.db.migrate and the dev server's button, say,
  # separate OS processes sharing only that database - never write and apply the draft at once.
  # Frozen forever for the reason Hologram.Migrator's keys are: runs of two Hologram versions must
  # exclude each other too. Provenance: first 8 bytes of md5("hologram_migrations_generator") as a
  # signed int64.
  #
  # Taken with pg_try_advisory_lock, never queued: a run that finds it taken returns at once rather
  # than run after the other on a draft and a database the other just changed.
  @generator_lock_key -2_174_484_243_514_013_754

  # The plan converged last, with the plan generation it began in: a plan whose generation was
  # forgotten since counts as unstored, even when a converge stored it after the forgetting.
  @plan_key {__MODULE__, :plan}

  # A reference made anew each time the plan is forgotten, so a converge storing its plan once it's
  # done can tell ops replaced tables since it began.
  @plan_generation_key {__MODULE__, :plan_generation}

  @status_key {__MODULE__, :status}

  # The hash of the data model the stored status was computed against, kept beside it.
  @status_model_key {__MODULE__, :status_model}

  # A reference made anew each time a status is stored, kept beside it, so a repair storing the
  # in-step status once it succeeded can tell no status was stored since the one it held.
  @status_stamp_key {__MODULE__, :status_stamp}

  @type run_result ::
          :done
          | :nothing_to_do
          | {:question, String.t(), pos_integer}
          | {:failed, String.t()}
          | :out_of_step
          | :rebuild_needed

  @type finalize_result :: {:finalized, String.t()} | :no_draft | run_result

  @type status :: :in_step | :mismatch | :out_of_step | :rebuild_needed

  @doc """
  Builds the dev database from the app's finalized migrations as a one-shot supervision child after
  the pool starts, and returns :ignore (no process stays running). Waits for the database first
  (see `Hologram.DB.await_database/1`), then runs `boot/4` with the app's migrations, its migration
  draft and its data model, and converges the index plan's indexes when the database is in step
  (see `converge_plan/2`).
  """
  @spec boot() :: :ignore
  def boot do
    DB.await_database()

    migrations = Loader.list!()
    model = Model.current()

    status = boot(migrations, Loader.draft(), model, Migrator.run_context())

    if status == :in_step do
      converge_plan(IndexPlan.plan(DB.mapping()), migrations)
    end

    :ignore
  end

  @doc """
  Brings the connected dev database up to the given finalized migrations, ordered by version, and
  returns its status against them, the given migration draft and the given data model (see
  `status/4`).

  On a session of its own holding the boot key and the migration lock (see
  `Hologram.Migrator.with_boot_lock/1`): claims a virgin database as one migrations manage, for
  the context's app and env, and brings the system tables to the running layout (see
  `Hologram.Migrator.ensure_managed!/1`), then applies what `refresh!/3` applies and records the
  data model (see `Hologram.DB.ModelHistory`). When the status is `:in_step`, it repairs the
  indexes the model derives (see `Hologram.Migrator.repair_indexes/1`), with `:mismatch` stored
  until the repair succeeds, so requests stay paused while an index the model derives is missing,
  and `:in_step` stored once it did. A repair that raises is logged as an error and returns
  `:mismatch`, which stays stored until a run, reload or boot repairs the index. A database schema
  reconciliation manages is left as it is, `:rebuild_needed`.

  Raises on what the production boot refuses about whose database it is: another app's or env's,
  Hologram schemas without a marker, system tables at a newer layout than the running one, a virgin
  database that isn't UTF8. Never raises because the database doesn't match the code: that's the
  status.
  """
  @spec boot(list(%{atom => any}), %{atom => any} | nil, %{atom => any}, %{atom => any}) ::
          status
  def boot(migrations, draft, model, context) do
    Connection.with_timeout(:infinity, fn ->
      Migrator.with_boot_lock(fn -> boot_locked(migrations, draft, model, context) end)
    end)
  end

  @doc """
  Applies the migration draft to the connected dev database - what mix holo.db.reset does on the
  database it claimed (see `claim!/1`), before the app starts - and returns what happened. Takes
  what `run/5` takes and runs its steps up to the amend, under the same generator key: first the
  finalized migrations, as `refresh!/3` applies them, then the draft ops past the ones the
  database applied. Writes nothing to the draft but the question `run/5` writes when those ops
  would give the rows other values than the whole draft, and compacts nothing. Repairs the indexes
  the model derives as `run/5` repairs them, and converges the given plan's as `run/5` converges
  them, so the indexes the queries need stand once the draft applied.

    * `:done` - the database applied draft ops
    * `:nothing_to_do` - there were no draft ops to apply
    * `{:question, path, line}` - the draft has a question to answer at the line of its file at the
      path, and none of its ops applied
    * `{:failed, reason}`, `:out_of_step` and `:rebuild_needed` - as for `run/5`

  Options: `:dir`, the directory of the draft (required), and `:plan`, as for `run/5`.
  """
  @spec apply_draft(
          list(%{atom => any}),
          %{atom => any} | nil,
          %{atom => any},
          %{atom => any},
          keyword
        ) :: run_result
  def apply_draft(migrations, draft, model, context, opts) do
    with_exits_trapped(fn ->
      run_and_converge(&apply_draft_generator/5, migrations, draft, model, context, opts)
    end)
  end

  @doc """
  Checks the draft's files in the migrations directory as a run or `apply_draft/5` checks them
  before they touch the database, and returns :ok, or `{:failed, reason}` for a draft file that
  needs a hand first: one a compaction or a finalize moved aside and didn't put back, a file a
  compaction left behind, or a draft.ex that isn't the text the given draft, or nil for none,
  compiled from. Lets mix holo.db.reset refuse before it drops the schemas. Options: `:dir`, the
  directory of the draft (required).
  """
  @spec check_draft_files(%{atom => any} | nil, keyword) :: :ok | {:failed, String.t()}
  def check_draft_files(draft, opts) do
    with :ok <- stranded_draft(opts) do
      draft_file_compiled(draft, opts)
    end
  end

  @doc """
  Claims the connected dev database and brings its system tables to the running layout, as
  `boot/4` does first, and returns :ok: what `run/5` needs before it runs on a database no boot
  prepared, as mix holo.db.migrate's. Applies no migration and repairs no index. On a session
  of its own holding the boot key and the migration lock, so it waits for a booting server. Raises
  as `boot/4` raises about whose database it is, and leaves a database schema reconciliation
  manages as it is.
  """
  @spec claim!(%{atom => any}) :: :ok
  def claim!(context) do
    Connection.with_timeout(:infinity, fn ->
      Migrator.with_boot_lock(fn -> claim_locked(context) end)
    end)

    :ok
  end

  @doc """
  Converges the given index plan's indexes on the connected dev database (see
  `Hologram.DB.IndexBuilder.converge/3`) when its stored status (see `stored_status/0`) is `:in_step`
  and the plan differs from the one it last converged to, or a run applied ops since, as they can
  replace the tables its indexes stand on, and stores the plan. Returns :ok. The given migrations
  are the app's finalized ones.

  On a session of its own with no statement timeout, as the index builder runs, and with no pause
  between the steps: dev is one node, and live reload reports done only once the indexes stand. A
  database out of step is skipped, since its tables need not be the ones the plan indexes. A step
  that fails is logged as an error, and the plan left unstored for the next boot or reload.

  The session is linked to the caller, but its exit, as when PostgreSQL restarts midway, doesn't
  take the caller down: the call that finds the session gone raises or exits in the caller.
  """
  @spec converge_plan(%{String.t() => %{String.t() => map}}, list(%{atom => any})) :: :ok
  def converge_plan(plan, migrations) do
    if stored_status() == :in_step and plan != stored_plan() do
      with_exits_trapped(fn -> converge_and_store(plan, migrations) end)
    end

    :ok
  end

  @doc """
  Turns the migration draft into a finalized migration - what mix holo.db.finalize
  does - and returns what happened. Takes what `run/5` takes, and runs it first, under the same
  generator key, so the draft holds everything the model changed and the dev database applied it.

    * `{:finalized, path}` - the run was done or had nothing to do, and draft.ex is now the
      finalized migration at the path (see `Hologram.Migration.Generator.finalize_draft/4`),
      shadow-verified after the given finalized migrations. The dev database records it as
      applied, from the ops it applied as the draft, without running it (see `refresh!/3`)
    * `:no_draft` - the run was done or had nothing to do, and there's no draft.ex to finalize
    * `{:failed, reason}` - also when finalizing failed, as when the shadow verification found
      the finalized migration doesn't produce the model's schema, the draft holds no ops, or it
      isn't the draft the dev database applied, as when it was saved since the run: draft.ex then
      stays as it was. Or when the dev database didn't record the finalized
      migration as applied: the file stays finalized, and the reason says why
    * anything else `run/5` returns, with nothing finalized

  Finalizing asks no question: the run asked them all while the draft was written.

  Options: as for `run/5`.
  """
  @spec finalize(
          list(%{atom => any}),
          %{atom => any} | nil,
          %{atom => any},
          %{atom => any},
          keyword
        ) ::
          finalize_result
  def finalize(migrations, draft, model, context, opts) do
    # The formatter finalize_draft formats the finalized file with.
    context = Map.put_new(context, :format, Keyword.get(opts, :format, & &1))

    with_exits_trapped(fn ->
      run_on_session(&finalize_generator/5, migrations, draft, model, context, opts)
    end)
  end

  @doc """
  Applies the given finalized migrations, ordered by version, to the connected dev database when
  it applied no migration draft (see `Hologram.Migrator.draft_row/0`), and records the given data
  model (see `Hologram.DB.ModelHistory`). Returns :ok.

  On a session of its own, under the migration lock. The indexes the applied migrations derive and
  the database lacks are built first, as the production boot builds them (see
  `Hologram.Migrator.create_missing_indexes/1`). A database that applied a draft gets nothing
  applied, since a finalized migration it hasn't applied beside a draft is out of step (see
  `status/4`) - except the draft finalized: the one pending migration holds the applied draft's
  ops and Elixir fns, and sorts after every applied migration (see `status/4`), so it's recorded as applied, from the ops the database
  applied as the draft, without running it, and the draft row deleted, in one transaction. A
  database that applied a migration the code doesn't have, or a migration file edited since, gets
  nothing applied either, being out of step too. Nor does one schema reconciliation manages.

  The session is linked to the caller, but its exit, as when PostgreSQL restarts midway, doesn't
  take the caller down: the call that finds the session gone raises or exits in the caller.

  A migration that fails to render or apply is logged as an error. A render failure applies none
  of them, and an apply failure keeps the ones before it applied (see
  `Hologram.Migrator.apply_pending/3`). The status then says `:mismatch`, and mix
  holo.db.migrate reports the error.
  """
  @spec refresh!(list(%{atom => any}), %{atom => any}, %{atom => any}) :: :ok
  def refresh!(migrations, model, context) do
    with_exits_trapped(fn ->
      migrations
      |> refresh_on_session(model, context)
      |> log_refresh_error()
    end)
  end

  @doc """
  Brings the connected dev database along on a live reload, and returns its status, `:mismatch`
  when the repair below raised: applies what `refresh!/3` applies, computes the status against the
  given finalized migrations, ordered by version, migration draft and data model as `status/4`
  does, and when it's `:in_step` repairs the indexes the model derives (see
  `Hologram.Migrator.repair_indexes/1`), as `boot/4` does, so an index a finalized migration's
  apply failed to build after it committed is built then. From the start, while what
  `refresh!/3` applies builds its indexes and while the repair runs, the stored status is
  `:mismatch`, so requests stay paused while an index the model derives is missing, and it's
  `:in_step` once the repair succeeded, unless a status was stored since. A repair that raises
  is logged as an error and leaves `:mismatch`, until a run, reload or boot repairs the index. The
  repair runs on a session of its own, under the migration lock, and computes the status again
  once it holds it: when another process applied a migration in between, so the database is no
  longer in step, it repairs nothing, and stores and returns the status it computed.

  The sessions are linked to the caller, but their exit, as when PostgreSQL restarts midway,
  doesn't take the caller down: the call that finds the session gone raises or exits in the
  caller.
  """
  @spec reload(list(%{atom => any}), %{atom => any} | nil, %{atom => any}, %{atom => any}) ::
          status
  def reload(migrations, draft, model, context) do
    put_mismatch(model)
    refresh!(migrations, model, context)

    case held_status(migrations, draft, model, context) do
      {:in_step, stamp} ->
        with_exits_trapped(fn ->
          repair_on_session(model, stamp, {migrations, draft, context})
        end)

      status ->
        status
    end
  end

  @doc """
  Stores `:mismatch` as the status of the dev database, computed against the given data model, so
  requests pause until a status computation stores another, as a live reload's does (see
  `reload/4`). Returns :ok.
  """
  @spec put_mismatch(%{atom => any}) :: :ok
  def put_mismatch(model) do
    with_status_lock(fn -> put_status(:mismatch, model) end)

    :ok
  end

  @doc """
  Returns the options a generator run on the app's migration draft takes (see `run/5`): the
  directory of the draft (see `Hologram.Migration.Loader.migrations_dir!/0`), the namespace of the
  app's migrations, and the project's own formatter and its options, its line length among them, so
  what the run writes, and the draft it compacts, is formatted the way mix format formats it, and a
  format check finds nothing to change, and the directory a finalized migration's starting test
  file goes to (see `migrations_test_dir/1`). Raises when the project's draft is in another app's
  directory, as an umbrella sibling's (see
  `Hologram.Migration.Loader.validate_project_draft_in_app!/0`). Requires a Mix project context.
  """
  @spec app_run_opts() :: keyword
  # sobelow_skip ["DOS.ModuleConcat"]
  def app_run_opts do
    dir = Loader.migrations_dir!()
    Loader.validate_project_draft_in_app!()

    {format, formatter_opts} = app_formatter()

    [
      dir: dir,
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      namespace: Module.concat(Reflection.otp_app_root(), "Migrations"),
      format: format,
      formatter_opts: formatter_opts,
      test_dir: migrations_test_dir(dir)
    ]
  end

  @doc """
  Returns the directory the starting test files of the migrations in the given directory,
  `app/migrations` in an app's directory, are written to: `test/migrations` in that app's directory.
  """
  @spec migrations_test_dir(String.t()) :: String.t()
  def migrations_test_dir(migrations_dir) do
    migrations_dir
    |> Path.dirname()
    |> Path.dirname()
    |> Path.join("test/migrations")
  end

  @doc """
  Runs `run/5` - the generator run the dev server's button makes - on the app's finalized
  migrations, its migration draft and the current data model (see
  `Hologram.Entity.Model.current/0`), with `app_run_opts/0` and the index plan of the current
  mapping (see `Hologram.DB.IndexPlan.plan/1`), and returns what `run/5` returns. The caller waits
  for the model first (see `Hologram.LiveReload.await_model/0`). Reading any of them
  raising, as with the model under a hold, returns failed with the error's message.
  """
  @spec run() :: run_result
  def run do
    status_stamp = status_stamp()
    model = Model.current()

    opts =
      app_run_opts()
      |> Keyword.put(:plan, fn -> IndexPlan.plan(DB.mapping()) end)
      |> Keyword.put(:status_stamp, status_stamp)

    run(Loader.list!(), Loader.draft(), model, Migrator.run_context(), opts)
  rescue
    error -> {:failed, Exception.message(error)}
  end

  @doc """
  Brings the connected dev database, the migration draft and the given data model in step - the
  generator run mix holo.db.migrate and the dev server's button make - and returns what
  happened. The given finalized migrations, ordered by version, and the given draft (see
  `Hologram.Migration.Loader.draft/0`), or nil for none, are the code's. The model is read once
  by the caller, before the run: the run's own writes to the draft put the model under a hold.

    * `:done` - the database applied draft ops, ones in the draft before the run or ones it wrote
    * `:nothing_to_do` - the database, the draft and the model were in step already
    * `{:question, path, line}` - the draft has a question to answer at the line of its file at
      the path, one it held or one the run wrote, and the rest of what the run wrote waits for it.
      One the run wrote can also ask which values the rows that existed before the draft get,
      when the draft ops past the ones the database applied, applied on their own, would give
      them other values than the whole draft gives them, as production applies it: none of those
      ops are applied (see `Hologram.Migration.Generator.ask_backfill/3`)
    * `{:failed, reason}` - those ops would give the rows other values, or production would
      refuse them, and no backfill on a line the database applied makes the two match, or
      working out their values raised: none of them are applied, and the reason says how to go on. Or something raised, and the reason is its
      message: a finalized migration or the draft failed to apply, the draft failed to compile, folding the
      migrations and the draft raised, the draft rendered whole was refused, as a reset or a
      finalize would refuse it, with none of its ops applied past the ones applied before, the
      finalized migrations or the draft the database applied changed while the run waited for the
      migration lock, as by a live reload pass, with no draft ops applied, or another run holds the
      database. A draft the run wrote
      stays as written, and the next run applies it. Also when draft.ex isn't the text the given
      draft compiled from - saved since, deleted since, or there with no draft given since it
      fails to compile - or can't be read: the run then applies no draft ops and writes nothing,
      or, found after it applied the draft's ops, writes nothing. Or when draft.ex was saved after
      the run wrote it and before it compiled, and no longer begins with the ops the database
      applied and their Elixir fns' code: the save stays, and nothing is applied or recorded. Or
      when draft.ex.compacting is there, a draft a run moved aside to compact it and didn't put
      back, or draft.ex.finalizing, one a finalize moved aside and didn't put back
    * `:out_of_step` and `:rebuild_needed` - as `status/4` says, which only a reset fixes

  On a session of its own holding the generator key, and taking the migration lock for what it
  applies: first the finalized migrations, as `refresh!/3` applies them, then the draft ops past
  the ones the database applied (see `Hologram.Migrator.apply_draft_ops!/4`). Then it writes what
  takes the migrations and the draft to the model into the draft (see
  `Hologram.Migration.Generator.amend/4`), and compiles and applies it unless it asks a question.
  A run that applied draft ops compacts the draft to the end state of what it changes (see
  `Hologram.Migration.Compactor`) and records the compacted draft as the one the database applied.
  A compacted draft that fails to compile or doesn't produce the model is written back as it was,
  with a warning logged. A draft.ex saved while the run applies it stays as saved, uncompacted, and
  so does the draft the database records, with a warning logged.

  No shadow database verifies the draft: the dev database applying it is the check, and finalizing
  it verifies the chain. The status the run leaves is stored for `stored_status/0`, unless a status
  computed against another data model was stored since the run stored its own, or since the caller
  read the model, before the run stored any, as by a live reload pass beside the run, whose model
  is the newer one: the run then stores nothing and repairs nothing, leaving both to that pass, and
  a run that finds that before it applies any draft ops, with draft ops to apply or write for its
  model, fails, saying to run it again. A run that was
  done or had nothing to do and leaves the database in step repairs the indexes the model derives,
  as `boot/4` does, under the migration lock, so one an earlier apply failed to build after it
  committed is built. It stores `:mismatch` until the repair succeeds and `:in_step` once it did,
  unless a status was stored since, and fails when the repair raises, as over rows repeating a
  unique key, leaving `:mismatch` stored. Then, given a plan, it converges the plan's indexes (see
  `converge_plan/2`).

  The session is linked to the caller, but its exit, as when PostgreSQL restarts midway, doesn't
  take the caller down: the run returns failed.

  Options:
    * `:dir` - the directory of the draft (required)
    * `:namespace` and `:format` - as for `Hologram.Migration.Generator.amend/4`, `:format` also
      formatting the compacted draft
    * `:formatter_opts` - the formatter options the compacted draft is printed with, by default
      the vocabulary's locals_without_parens alone; mix holo.db.migrate passes the project's. Its
      `:line_length` is the width the comments written into the draft wrap at, 98 by default
    * `:plan` - a zero-arity function returning the index plan to converge once the run leaves
      the database in step (see `Hologram.DB.IndexPlan.plan/1`), none by default. It's called
      then, not as the run starts, so a newer plan a reload converged meanwhile isn't undone
    * `:status_stamp` - the stamp kept beside the status stored when the caller read the model,
      as `run/0` passes it, by default the one stored as the run starts
  """
  @spec run(list(%{atom => any}), %{atom => any} | nil, %{atom => any}, %{atom => any}, keyword) ::
          run_result
  def run(migrations, draft, model, context, opts) do
    with_exits_trapped(fn ->
      run_and_converge(&run_generator/5, migrations, draft, model, context, opts)
    end)
  end

  @doc """
  Returns whether the connected dev database matches the given finalized migrations, ordered by
  version, the given migration draft (see `Hologram.Migration.Loader.draft/0`), or nil for none, and
  the given data model, and stores the answer for `stored_status/0`. Only reads the database, and
  repairs no index: `boot/4`, `reload/4` and the runs, which repair them, store `:mismatch` in
  place of an `:in_step` they compute until the repair succeeds. The node computes and stores one
  status at a time, so the one stored last is the one computed last. The context carries the
  running :hologram_version.

    * `:rebuild_needed` - its marker says schema reconciliation manages it, which built it from the
      data model rather than the migrations
    * `:out_of_step` - it ran something the code no longer holds, which only a reset undoes: a
      finalized migration the code doesn't have, a migration file edited since it ran, a draft
      (see `Hologram.Migrator.draft_row/0`) the draft no longer begins with (no draft counts as
      one with no ops), or a draft beside a finalized migration it hasn't applied, like one a
      teammate merged or another branch's. The one such migration holding the very ops of the
      applied draft, or ops that count as those (see below), and its Elixir fns' code, and
      sorting after every migration it applied, is the draft finalized, which isn't out of step
    * `:mismatch` - what `mix holo.db.migrate` brings in step: finalized migrations it hasn't
      applied, the draft finalized, a draft with unanswered questions or with ops past the ones it
      applied, or a data model the finalized migrations and the draft don't produce, folding them
      raising included
    * `:in_step` - none of the above

  The ops are compared as `Hologram.Migration.HistoryCheck.comparable_ops/1` compares them, but
  ops that differ from the applied draft's only in constant backfills put on, changed or taken off
  count as those when, each rendered whole from the model of the finalized migrations the database
  applied, they leave the rows that predate the draft as the applied draft's do. The draft's code
  of the Elixir fns in the ops the database applied from it is compared too, as
  `Hologram.Migration.HistoryCheck.same_fn_code?/4` compares it, so an edit to one is out of step.
  So is the draft finalized's, against the applied draft's, once both went through the formatter
  finalize formats with (see `Hologram.Migration.HistoryCheck.same_formatted_fn_code?/5`): the
  context's :format, a function taking a source's text and returning it formatted, or by default
  the project's formatter, which requires a Mix project context then. A migration of the same ops
  with an fn written otherwise, as another branch's, is out of step.
  """
  @spec status(list(%{atom => any}), %{atom => any} | nil, %{atom => any}, %{atom => any}) ::
          status
  def status(migrations, draft, model, context) do
    with_status_lock(fn ->
      status = compute_status(migrations, draft, model, context)
      put_status(status, model)

      status
    end)
  end

  @doc """
  Returns the status last stored for the dev database (see `status/4`), `:mismatch` while the repair
  of the indexes that follows an `:in_step` one runs, or `:in_step` when none was stored, as for an
  app with no data model, whose dev database nothing computes it for.
  """
  @spec stored_status() :: status
  def stored_status do
    :persistent_term.get(@status_key, :in_step)
  end

  # How many draft ops the database applied: the draft row's.
  defp applied_count do
    case Migrator.draft_row() do
      nil -> 0
      applied_draft -> length(applied_draft.ops)
    end
  end

  # The indexes the applied migrations derive are built first, and the key replacements a stopped
  # run left finished, as the production boot does (see Hologram.Migrator.create_missing_indexes/1
  # and Hologram.Migrator.recover_replacements/1).
  defp apply_finalized(migrations, applied, pending, context) do
    pre_model = fold_applied(migrations, applied)

    forget_plan()
    Migrator.create_missing_indexes(pre_model)
    Migrator.recover_replacements(pre_model)
    Migrator.apply_pending(pending, pre_model, context)

    :ok
  rescue
    error -> {:error, "applying the migrations to the dev database failed", error}
  end

  # Applies the draft ops past the given number of them the database applied, when there are any,
  # and returns whether it applied any. The draft is rendered whole first, as finalizing it renders
  # it, so a draft that a reset or a finalize refuses doesn't apply in parts, like a default the
  # draft adds to its enum after a cut, which only its whole render sees. That folds it with its
  # every check too, which the rest needs, since it's folded without the check of filled adds (see
  # Hologram.Migrator.apply_draft_ops!/4). The indexes the ops the database applied derive are
  # built first, and the key replacements a stopped run left finished, as before finalized
  # migrations (see apply_finalized/4).
  #
  # The run worked the ops out from the history it read before the migration lock, which a live
  # reload pass can change meanwhile, as by applying a finalized migration another branch's code
  # holds. So under the lock, the database has to hold the given finalized migrations, and no other,
  # and the given number of the draft's ops as its applied draft, or the run applies nothing and
  # fails, saying to run it again. Held, the ops are checked to leave the rows that existed before
  # the draft as the whole draft would (see draft_fills/4), or nothing applies.
  defp apply_draft_rest(migrations, draft, applied_count, context, opts) do
    if length(draft.ops) > applied_count do
      finalized_model = fold_ops(migrations)
      Renderer.render(draft.ops, finalized_model)

      pre_model = Model.fold(finalized_model, Enum.take(draft.ops, applied_count))

      Migrator.with_migration_lock(fn ->
        apply_held_rest(
          migrations,
          draft,
          applied_count,
          {finalized_model, pre_model},
          context,
          opts
        )
      end)
    else
      false
    end
  end

  # The dev database applies the draft run by run, and production the finalized migration whole,
  # which can fill or cast the rows that existed before the draft otherwise, as with a default
  # changed after the run that filled a required add with it. The dev database holds what one
  # render of the ops it applied gives the rows (see apply_draft_rest/5's callers and
  # applied_prefix?/3), so the ops past them are compared, applied after that render, with the
  # whole draft's render (see Hologram.Migration.RowEffects). Returns :same when they leave the
  # rows alike. Otherwise the draft gets the question asking which values the rows get, answered
  # with a backfill on an applied line (see Hologram.Migration.DraftFills), also when production
  # would refuse the rows, or the run fails, naming the ways past, when no backfill makes the two
  # match.
  defp draft_fills(_draft, 0, _finalized_model, _opts), do: :same

  defp draft_fills(draft, applied_count, finalized_model, opts) do
    {applied, new} = Enum.split(draft.ops, applied_count)

    case row_effects(applied, new, draft.ops, finalized_model) do
      {:ok, dev, production} ->
        if RowEffects.same?(dev, production),
          do: :same,
          else: fills_differ(draft, applied_count, finalized_model, {dev, production}, opts)

      {:error, message} ->
        {:failed,
         "can't compare the values the rows that existed before the draft get in the dev " <>
           "database, which applies the draft run by run, with the ones the finalized " <>
           "migration would give them: #{message} - run mix holo.db.reset to apply the whole " <>
           "draft again"}
    end
  end

  defp row_effects(applied, new, ops, finalized_model) do
    {:ok, RowEffects.of([applied, new], finalized_model), RowEffects.of([ops], finalized_model)}
  rescue
    error -> {:error, Exception.message(error)}
  end

  # The search checks a backfill against the applied ops the dev database holds, as the next run's
  # applied_prefix?/3 does, which the draft's can differ from in backfills already answered. With
  # no answer, a column production refuses fails the run with no reset offered, since a reset
  # can't get past it: a dev database holding no such rows lets the draft through, and production
  # still refuses it.
  defp fills_differ(draft, applied_count, finalized_model, {dev, production}, opts) do
    differences = RowEffects.differences(dev, production)
    lines = new_lines(draft, applied_count)
    applied_ops = Migrator.draft_row().ops

    case DraftFills.backfill_answer(draft.ops, applied_ops, finalized_model, dev, production) do
      {:ok, answer} ->
        question =
          Map.merge(answer, %{
            lines: lines,
            refused_elsewhere: refused_elsewhere(differences, answer)
          })

        {:ok, path, [line | _lines]} = Generator.ask_backfill(draft, question, opts)

        {:question, path, line}

      :none ->
        case Enum.find(differences, &match?(%{production: {:refused, _table, _column}}, &1)) do
          nil -> {:failed, fills_differ_message(hd(differences), lines)}
          refused -> {:failed, refused_message(refused, lines)}
        end
    end
  end

  # The members whose rows production would refuse besides the answer's column, which a reset
  # offered with the answer would hide. A refused group of created rows counts too, also over the
  # answer's member. A column the draft's end holds no member of is named by its column.
  defp refused_elsewhere(differences, answer) do
    for %{production: {:refused, table, column}} = difference <- differences,
        {table, column} != answer.column,
        uniq: true,
        do: {difference.entity_type, difference.member || column}
  end

  defp fills_differ_message(difference, lines) do
    {numbers, them, their} = line_words(lines)

    "#{rows_differ(difference)}, and a backfill can't make the two match: production applies " <>
      "#{numbers} together with the lines above #{them}, the dev database applied #{them} on " <>
      "#{their} own. Run mix holo.db.reset to apply the whole " <>
      "draft again. " <> own_migration_advice("Or keep", numbers)
  end

  defp refused_message(difference, lines) do
    {numbers, them, their} = line_words(lines)

    "#{rows_differ(difference)}: production applies #{numbers} together with the lines above " <>
      "#{them}, the dev database applied #{them} on #{their} own. " <>
      own_migration_advice("Keep", numbers)
  end

  defp new_lines(draft, applied_count) do
    draft.ops
    |> Enum.drop(applied_count)
    |> Enum.map(& &1[:line])
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end

  defp line_words(lines) do
    {noun, them, their} =
      if match?([_line], lines), do: {"line", "it", "its"}, else: {"lines", "them", "their"}

    {"#{noun} #{Generator.line_numbers(lines)}", them, their}
  end

  defp own_migration_advice(lead, numbers) do
    "#{lead} the change for a migration of its own: undo it in the code and take #{numbers} out " <>
      "of the draft, run mix holo.db.finalize, then make the change again and run mix holo.db.migrate"
  end

  # A difference names the entity type of its table, also for a group of rows a create made in it,
  # and the column by its member, or by its name when the draft's end holds no member of it, as for
  # a column a later line deletes.
  defp rows_differ(%{production: {:refused, _table, _column}} = difference) do
    "the finalized migration would refuse #{inspect(difference.entity_type)} rows that " <>
      "existed before the draft, over the #{column_name(difference)} values the dev database " <>
      "gave them"
  end

  defp rows_differ(%{column: nil, entity_type: entity_type}) do
    "the finalized migration would make other #{inspect(entity_type)} rows from the rows that " <>
      "existed before the draft than the dev database made"
  end

  defp rows_differ(difference) do
    "existing #{inspect(difference.entity_type)} rows would get other " <>
      "#{column_name(difference)} values in production than the dev database gave them"
  end

  defp column_name(%{member: nil, column: column}), do: "#{inspect(column)} column"

  defp column_name(%{member: member}), do: inspect(member)

  defp apply_held_rest(migrations, draft, applied_count, models, context, opts) do
    {finalized_model, pre_model} = models

    if history_held?(migrations, draft, applied_count, finalized_model) do
      with :same <- draft_fills(draft, applied_count, finalized_model, opts) do
        forget_plan()
        Migrator.create_missing_indexes(pre_model)
        Migrator.recover_replacements(pre_model)
        Migrator.apply_draft_ops!(draft, Enum.drop(draft.ops, applied_count), pre_model, context)

        true
      end
    else
      {:failed, "the dev database changed while the run waited for it - run it again"}
    end
  end

  defp history_held?(migrations, draft, applied_count, finalized_model) do
    held_draft? =
      case Migrator.draft_row() do
        nil ->
          applied_count == 0

        applied_draft ->
          length(applied_draft.ops) == applied_count and
            applied_prefix?(applied_draft, draft, fn -> finalized_model end)
      end

    held_draft? and Migrator.applied_versions() == MapSet.new(migrations, & &1.version)
  end

  defp apply_draft_rest(_migrations, nil, _context, _opts), do: false

  defp apply_draft_rest(migrations, draft, context, opts),
    do: apply_draft_rest(migrations, draft, applied_count(), context, opts)

  # The run's steps up to the amend: past them the database applied the finalized migrations and
  # the draft's ops, unless a step returns why not. Returns {:applied, whether it applied draft ops}.
  defp apply_draft_steps(migrations, draft, model, context, opts) do
    with :ok <- check_draft_files(draft, opts),
         :ok <- run_refresh(migrations, model, context, opts[:status_stamp]),
         :mismatch <- held_run_status(migrations, draft, model, context, opts[:status_stamp]),
         :ok <- draft_question(draft, opts),
         applied? when is_boolean(applied?) <- apply_draft_rest(migrations, draft, context, opts) do
      {:applied, applied?}
    end
  end

  # A run that applied draft ops stores the status they leave.
  defp apply_draft_generator(migrations, draft, model, context, opts) do
    case apply_draft_steps(migrations, draft, model, context, opts) do
      {:applied, true} ->
        leave_status(migrations, draft, model, context)
        :done

      {:applied, false} ->
        :nothing_to_do

      {:in_step, stamp} ->
        model
        |> repair_in_run!(stamp, {migrations, draft, context})
        |> repaired_run_result()

      result ->
        result
    end
  end

  defp boot_locked(migrations, draft, model, context) do
    if claim_locked(context) != :rebuild_needed do
      migrations
      |> refresh_locked(model, context)
      |> log_refresh_error()
    end

    case held_status(migrations, draft, model, context) do
      {:in_step, stamp} -> repair_logged(model, stamp, nil)
      status -> status
    end
  end

  # Returns :rebuild_needed for a database schema reconciliation manages, left as it is.
  defp claim_locked(context) do
    {:ok, upgraded} = Connection.transaction(fn -> claim_and_upgrade(context) end)

    if upgraded != :rebuild_needed do
      SchemaReconciler.log_system_upgrades(upgraded)
    end

    upgraded
  end

  defp claim_and_upgrade(context) do
    case Migrator.ensure_managed!(context) do
      :rebuild_needed -> :rebuild_needed
      _claimed_or_managed -> SchemaReconciler.upgrade_system_tables!(context)
    end
  end

  # Compacts the draft the database applied whole (see Hologram.Migration.Compactor), and returns
  # the draft it leaves. The compacted draft is written and compiled, and kept when the finalized
  # migrations and it produce the model, as the steps did. Then it's recorded as the draft the
  # database applied, with no op applied: the rows went through the steps already, and the rules
  # merge only steps that leave the rows as the merged lines do. Anything failing on the way leaves
  # the draft as it was, and is logged as a warning: the draft still holds what it did.
  defp compact_draft(_migrations, %{source_code: nil} = draft, _model, _context, _opts), do: draft

  defp compact_draft(migrations, draft, model, context, opts) do
    formatter_opts =
      Keyword.get_lazy(opts, :formatter_opts, fn ->
        [locals_without_parens: Migration.locals_without_parens()]
      end)

    case Compactor.compact(draft.source_code, formatter_opts) do
      source_code when source_code == draft.source_code ->
        draft

      compacted_source ->
        # The project's formatter runs over the printed text, so its plugins apply too.
        format = Keyword.get(opts, :format, & &1)
        keep_compacted(migrations, draft, format.(compacted_source), model, context, opts)
    end
  rescue
    error -> uncompacted(draft, error, opts)
  end

  defp compute_status(migrations, draft, model, context) do
    case read_applied() do
      :rebuild_needed ->
        :rebuild_needed

      {recorded, applied_draft} ->
        pending = Migrator.pending(migrations, MapSet.new(recorded, & &1.version))
        draft_ops = if draft, do: draft.ops, else: []

        cond do
          out_of_step?(recorded, migrations, pending, applied_draft, draft, context) ->
            :out_of_step

          in_step?(migrations, pending, applied_draft, draft_ops, model) ->
            :in_step

          true ->
            :mismatch
        end
    end
  end

  # Ops about to apply can drop or replace the tables the stored plan's indexes stand on, so the
  # next converge_plan/2 converges the plan again, even when it's the one stored, and a converge
  # that began before doesn't store its plan once done. Called under the migration lock, before the
  # ops apply: a converge beginning after it takes each step under the lock, so it's done only once
  # the ops applied.
  # The stored plan, unless ops forgot its generation since, as when a converge checked the
  # generation and stored its plan with a forgetting in between.
  defp stored_plan do
    case :persistent_term.get(@plan_key, nil) do
      {generation, plan} ->
        if generation == :persistent_term.get(@plan_generation_key, nil), do: plan

      _other ->
        nil
    end
  end

  defp forget_plan do
    :persistent_term.put(@plan_generation_key, make_ref())
    :persistent_term.erase(@plan_key)
  end

  # The run's result stands whatever the converge does: a step that fails is logged (see
  # converge_plan/2), and so is working out the plan raising, or an exit, as of its session gone
  # when PostgreSQL restarts.
  defp converge_after_run(plan_fun, migrations) do
    converge_plan(plan_fun.(), migrations)
  rescue
    error ->
      Logger.error(
        "Hologram: building the indexes the queries need in the dev database failed: " <>
          Exception.message(error)
      )
  catch
    :exit, reason ->
      Logger.error(
        "Hologram: building the indexes the queries need in the dev database failed: " <>
          Exception.format_exit(reason)
      )
  end

  # A step that fails, like an index over values too long for it, is logged and the plan left
  # unstored, so the next boot or reload tries it again: the boot never raises on data. So is a plan
  # converged while ops replaced tables its indexes may stand on (see forget_plan/0). The plan stored
  # before goes first, since the steps taken before one fails can drop its indexes, and a plan
  # coming back to it would find it stored and skip it.
  defp converge_and_store(plan, migrations) do
    :persistent_term.erase(@plan_key)

    generation = :persistent_term.get(@plan_generation_key, nil)

    outcome =
      Migrator.with_migration_connection(fn ->
        Connection.with_timeout(:infinity, fn ->
          IndexBuilder.converge(plan, migrations, step_pause_ms: 0)
        end)
      end)

    case outcome do
      :ok ->
        if :persistent_term.get(@plan_generation_key, nil) == generation do
          :persistent_term.put(@plan_key, {generation, plan})
        end

      {:undone, step} ->
        Logger.error(
          "Hologram: building the indexes the queries need in the dev database failed: a step " <>
            "it took came up again - #{inspect(step)}"
        )
    end
  rescue
    error ->
      Logger.error(
        "Hologram: building the indexes the queries need in the dev database failed: " <>
          Exception.message(error)
      )
  end

  # What the run does once the draft is amended: a draft with no new question is compiled and its
  # new ops applied. A run that applied ops compacts the draft and stores the status they leave.
  defp finish_run(:nothing_to_do, true, migrations, draft, model, context, opts) do
    compacted = compact_draft(migrations, draft, model, context, opts)

    leave_status(migrations, compacted, model, context)
    :done
  end

  defp finish_run(:nothing_to_do, false, _migrations, _draft, _model, _context, _opts),
    do: :nothing_to_do

  defp finish_run(
         {:ok, path, [line | _lines]},
         _applied?,
         _migrations,
         _draft,
         _model,
         _context,
         _opts
       ) do
    {:question, path, line}
  end

  # The compile reads draft.ex again, so a save since the amend wrote it compiles in its place: one
  # that keeps the ops the database applied, and their Elixir fns' code, is applied as the draft,
  # and any other stays as saved, with nothing applied or recorded.
  defp finish_run({:ok, path, []}, _applied?, migrations, draft, model, context, opts) do
    written = Generator.compile_draft(path)
    applied_draft = Migrator.draft_row()

    if applied_draft == nil or
         applied_prefix?(applied_draft, written, fn -> fold_ops(migrations) end) do
      draft_count = if draft, do: length(draft.ops), else: 0

      with applied? when is_boolean(applied?) <-
             apply_draft_rest(migrations, written, draft_count, context, opts) do
        compacted = compact_draft(migrations, written, model, context, opts)

        leave_status(migrations, compacted, model, context)
        :done
      end
    else
      {:failed,
       "#{Path.relative_to_cwd(path)} no longer begins with the ops the dev database applied, " <>
         "as when it was saved while the run wrote it - wait for the reload, then run again"}
    end
  end

  # The first question the draft holds, at its line in draft.ex in the draft's directory.
  defp draft_question(nil, _opts), do: :ok

  defp draft_question(draft, opts) do
    case Loader.unresolved(draft.ops) do
      [] -> :ok
      [op | _ops] -> {:question, draft_path(opts), op.line}
    end
  end

  # The run writes below what draft.ex holds, so draft.ex has to hold the draft the run applies: one
  # saved since it compiled, or that failed to compile, would get sections written for another
  # draft, or be written over when no draft compiled, and one deleted since would leave the
  # database applying ops no file holds. A draft with no text to compare, as one holding a NUL has
  # (see Hologram.Migration), is taken as it is.
  defp draft_file_compiled(%{source_code: nil}, _opts), do: :ok

  defp draft_file_compiled(draft, opts) do
    path = draft_path(opts)
    shown_path = Path.relative_to_cwd(path)
    source_code = if draft, do: draft.source_code

    case File.read(path) do
      {:ok, ^source_code} ->
        :ok

      {:ok, _text} ->
        {:failed,
         "#{shown_path} changed since it last compiled - wait for the reload, or fix what keeps " <>
           "it from compiling, then run again"}

      {:error, :enoent} when draft == nil ->
        :ok

      {:error, :enoent} ->
        {:failed,
         "#{shown_path} was deleted since it last compiled - wait for the reload, then run again"}

      {:error, reason} ->
        {:failed, "can't read #{shown_path}: #{:file.format_error(reason)}"}
    end
  end

  # Where compacting writes the compacted text before it moves it to draft.ex, and where a failed
  # install moves draft.ex aside to check it.
  defp compacted_path(opts), do: draft_path(opts) <> ".compacted"

  # Where compacting moves draft.ex aside while it writes the compacted text.
  defp compacting_path(opts), do: draft_path(opts) <> ".compacting"

  defp draft_exists?(opts) do
    opts
    |> draft_path()
    |> File.exists?()
  end

  defp draft_path(opts) do
    opts
    |> Keyword.fetch!(:dir)
    |> Path.join("draft.ex")
  end

  # An exit signal from a process linked before the trap, as the caller's parent or supervisor, or
  # from one still alive, was sent to stop this one, so it's acted on as it would have been
  # untrapped, whether its sender is gone by now or not. The rest come from what the trapped
  # function linked and is gone: the sessions it opened.
  defp drop_trapped_exits(earlier_links) do
    receive do
      {:EXIT, pid, reason} ->
        if reason != :normal and (pid in earlier_links or Process.alive?(pid)), do: exit(reason)
        drop_trapped_exits(earlier_links)
    after
      0 -> :ok
    end
  end

  # Past the run, which left draft.ex holding what the dev database applied, unless it was saved
  # since: the draft finalized has to be the applied one, as refresh_locked/3 records it only then.
  # The status is stored again for the finalized migrations and no draft, whether recording the
  # finalized one went through or not.
  defp finalize_generator(migrations, draft, model, context, opts) do
    with result when result in [:done, :nothing_to_do] <-
           run_generator(migrations, draft, model, context, opts),
         true <- draft_exists?(opts) || :no_draft do
      applied_draft = Migrator.draft_row()
      take_model = fn -> fold_ops(migrations) end

      applied? = fn migration ->
        applied_draft != nil and finalized?([migration], applied_draft, take_model, context)
      end

      migration =
        Generator.finalize_draft(
          migrations,
          model,
          DateTime.utc_now(),
          Keyword.put(opts, :applied?, applied?)
        )

      path = Path.join(opts[:dir], "#{migration.version}.ex")
      # credo:disable-for-next-line Credo.Check.Refactor.AppendSingleItem
      finalized = migrations ++ [migration]

      refreshed = run_refresh(finalized, model, context)

      # In step once the dev database recorded the finalized migration, here or in a dev server's
      # reload beside.
      case {refreshed, run_status(finalized, nil, model, context)} do
        {:ok, :in_step} ->
          {:finalized, path}

        {:ok, status} ->
          {:failed, not_recorded(path, "the dev database's status is #{inspect(status)}")}

        {{:failed, reason}, _status} ->
          {:failed, not_recorded(path, reason)}
      end
    end
  end

  defp not_recorded(path, reason) do
    "finalized the migration draft as #{Path.relative_to_cwd(path)}, but the dev database didn't " <>
      "record it as applied - run mix holo.db.migrate to see what to do: #{reason}"
  end

  # The draft finalized: the one migration the database hasn't applied holds the applied draft's
  # ops, or ops that leave the rows as those did (see same_ops_or_rows?/3), from the model the given
  # function returns, the one of the migrations the database applied, and their Elixir fns are the
  # code that ran. Finalize formats the finalized file with the project's formatter, whose plugins
  # can rewrite an fn, so both sides go through it before their fns are compared.
  defp finalized?([migration], applied_draft, take_model, context) do
    same_ops_or_rows?(applied_draft.ops, migration.ops, take_model) and
      HistoryCheck.same_formatted_fn_code?(
        applied_draft.ops,
        applied_draft.source_code,
        migration.ops,
        Map.get(migration, :source_code),
        fn -> fn_format(context) end
      )
  end

  defp finalized?(_pending, _applied_draft, _take_model, _context), do: false

  # The applied draft finalized, recorded in its place without running: only when it sorts after
  # every migration the database applied, as a finalized draft does. One sorting before them, as a
  # branch switch can bring, would run before them where the migrations replay, so recording it
  # after them leaves a database the replay wouldn't build.
  defp adoptable?(pending, applied_draft, applied_versions, take_model, context) do
    finalized?(pending, applied_draft, take_model, context) and
      Enum.all?(applied_versions, &(&1 < hd(pending).version))
  end

  # The formatter finalize formats the finalized file with: the run's, or the project's.
  defp fn_format(context) do
    case Map.fetch(context, :format) do
      {:ok, format} -> format
      :error -> elem(app_formatter(), 0)
    end
  end

  defp app_formatter do
    Loader.migrations_dir!()
    |> Path.join("migration.ex")
    |> Format.formatter_for_file()
  end

  # A raise's message, or an exit's reason, in full: mix holo.db.migrate prints all of it, and
  # the dev server's notice shows its first line. A statement the database refused raises as a
  # match on its {:error, exception}, whose own message says what went wrong.
  defp error_message(%MatchError{term: {:error, error}}) when is_exception(error) do
    error_message(error)
  end

  defp error_message(error) when is_exception(error) do
    error
    |> Exception.message()
    |> String.trim()
  end

  defp error_message(reason) do
    error_message(%RuntimeError{message: Exception.format_exit(reason)})
  end

  defp fold_applied(migrations, applied) do
    migrations
    |> Enum.filter(&MapSet.member?(applied, &1.version))
    |> Enum.reduce(Model.empty(), &Model.fold(&2, &1.ops))
  end

  defp fold_ops(migrations) do
    Enum.reduce(migrations, Model.empty(), &Model.fold(&2, &1.ops))
  end

  # A version the database applied that no file holds, or a file edited since it applied.
  defp history_changed?(recorded, migrations, context) do
    known_versions = MapSet.new(migrations, & &1.version)

    Enum.any?(recorded, &(not MapSet.member?(known_versions, &1.version))) or
      recorded
      |> HistoryCheck.changed(migrations, context.hologram_version)
      |> Enum.any?(&match?({:edited, _version, _path}, &1))
  end

  # draft.ex is moved aside before its text is checked against the draft's, so a save before the
  # move is seen, and one after it lands in a new draft.ex, which the compacted text, written only
  # where no file is, never replaces. A save keeps the draft uncompacted, the database's record
  # included, which holds the ops that ran.
  defp keep_compacted(migrations, draft, compacted_source, model, context, opts) do
    path = draft_path(opts)
    aside_path = compacting_path(opts)
    File.rename!(path, aside_path)

    with true <- File.read(aside_path) == {:ok, draft.source_code} || :saved_before,
         :ok <- write_new_file(path, compacted_source, aside_path, opts) do
      install_compacted(migrations, draft, compacted_source, model, context, opts)
    else
      :saved_before ->
        Generator.put_back_draft(aside_path, path)
        saved_while_compacting(draft, path)

      :saved_after ->
        File.rm(aside_path)
        saved_while_compacting(draft, path)
    end
  end

  # Past the compacted text's write, with the draft as it was aside.
  defp install_compacted(migrations, draft, compacted_source, model, context, opts) do
    compacted =
      opts
      |> draft_path()
      |> Generator.compile_draft()

    # The compile reads draft.ex again, so a save since the write would compile in its place.
    if compacted.source_code != compacted_source do
      raise "#{Path.relative_to_cwd(draft_path(opts))} changed while the compacted text compiled"
    end

    if not produces?(migrations, compacted.ops, model) do
      raise "the finalized migrations and the compacted draft don't produce the data model"
    end

    if not keeps_rows?(draft, compacted, migrations, opts) do
      raise "the compacted draft isn't shown to leave the rows that predate the draft as the " <>
              "draft does"
    end

    # A row with no ops would hold back the pending finalized migrations, which match no draft.
    Migrator.with_migration_lock(fn ->
      if compacted.ops == [],
        do: Migrator.delete_draft_row(),
        else: Migrator.replace_draft_row(compacted, model, context)
    end)

    opts
    |> compacting_path()
    |> File.rm()

    compacted
  rescue
    error -> restore_uncompacted(draft, compacted_source, error, opts)
  catch
    :exit, reason -> restore_uncompacted(draft, compacted_source, reason, opts)
  end

  # The compacted draft leaves the rows that predate the draft as the draft does, each rendered whole
  # from the finalized migrations' model, which is what dev's rows hold and what production does
  # with the draft (see Hologram.Migration.RowEffects.same_rows?/4). Its Elixir fns are compared by
  # their code, which a compaction moves and merges, renaming the functions they compile to. Both
  # sources are read through the formatter the compacted text went through, so what its plugins
  # rewrite reads alike, trusting a rewrite to keep what an fn computes, as finalize does (see
  # Hologram.Migration.HistoryCheck.same_formatted_fn_code?/5). A fill by an fn whose code can't be
  # read keeps the draft uncompacted.
  defp keeps_rows?(draft, compacted, migrations, opts) do
    format = Keyword.get(opts, :format, & &1)

    RowEffects.same_rows?(
      draft.ops,
      compacted.ops,
      fold_ops(migrations),
      {HistoryCheck.fn_codes(draft.ops, draft.source_code, format),
       HistoryCheck.fn_codes(compacted.ops, compacted.source_code, format)}
    )
  end

  # Stores the status the run leaves, and repairs the indexes when it's in step - unless a live
  # reload pass beside the run stored a status computed against another model since the run stored
  # its own, before it applied anything: that model is newer than the one the run read at its start,
  # and the pass repairs the indexes itself. The status the run computed decides the repair, not the
  # stored one.
  defp leave_status(migrations, draft, model, context) do
    held =
      with_status_lock(fn ->
        if stored_for?(model) do
          migrations
          |> compute_status(draft, model, context)
          |> hold_status(model)
        end
      end)

    with {:in_step, stamp} <- held do
      repair_in_run!(model, stamp, {migrations, draft, context})
    end

    :ok
  end

  defp log_refresh_error(:ok), do: :ok

  defp log_refresh_error({:error, what, error}) do
    Logger.error(
      "Hologram: #{what} - run mix holo.db.migrate to see what to do: " <>
        Exception.message(error)
    )
  end

  # Past out_of_step?/6, the draft begins with the applied draft's ops, so a draft as long as those is
  # those. A draft with an unanswered question never is in step: produces?/3 folds it, and a resolve!
  # op doesn't fold.
  defp in_step?(migrations, pending, applied_draft, draft_ops, model) do
    applied_count = if applied_draft, do: length(applied_draft.ops), else: 0

    pending == [] and length(draft_ops) == applied_count and
      produces?(migrations, draft_ops, model)
  end

  defp out_of_step?(recorded, migrations, pending, applied_draft, draft, context) do
    applied = MapSet.new(recorded, & &1.version)

    history_changed?(recorded, migrations, context) or
      (applied_draft != nil and
         not adoptable?(
           pending,
           applied_draft,
           applied,
           fn -> fold_applied(migrations, applied) end,
           context
         ) and
         (pending != [] or
            not applied_prefix?(applied_draft, draft, fn -> fold_ops(migrations) end)))
  end

  # The draft begins with the ops the database applied from the draft, or with ops that leave the
  # rows as those did (see same_ops_or_rows?/3), from the model the given function returns, the
  # finalized migrations' one. And their Elixir fns are the code that ran: an edited one would fill
  # the rows otherwise where the draft runs next.
  defp applied_prefix?(applied_draft, nil, take_model) do
    applied_prefix?(applied_draft, %{ops: [], source_code: nil}, take_model)
  end

  defp applied_prefix?(applied_draft, draft, take_model) do
    applied_count = length(applied_draft.ops)
    leading_ops = Enum.take(draft.ops, applied_count)

    applied_count <= length(draft.ops) and
      same_ops_or_rows?(applied_draft.ops, leading_ops, take_model) and
      HistoryCheck.same_fn_code?(
        applied_draft.ops,
        applied_draft.source_code,
        leading_ops,
        draft.source_code
      )
  end

  # The given ops are the applied ones, as HistoryCheck.comparable_ops/1 compares them, or differ
  # from them only in constant backfills put on, changed or taken off, which leave the rows that
  # predate the draft as the applied ones did. Dev's rows are what one render of the applied ops
  # gives them, so the two are rendered whole from the model the given function returns, taken only
  # then, and compared (see Hologram.Migration.RowEffects.same_rows?/3). That compares Elixir fn
  # backfills by name only, so the callers compare their code too: an edited one stays out of step.
  # A render or fold raising, as one refusing the edited ops, means they don't leave the same rows.
  defp same_ops_or_rows?(applied_ops, ops, take_model) do
    cond do
      HistoryCheck.comparable_ops(applied_ops) == HistoryCheck.comparable_ops(ops) ->
        true

      comparable_without_constant_backfills(applied_ops) ==
          comparable_without_constant_backfills(ops) ->
        same_rows_kept?(applied_ops, ops, take_model)

      true ->
        false
    end
  end

  defp same_rows_kept?(applied_ops, ops, take_model) do
    RowEffects.same_rows?(applied_ops, ops, take_model.())
  rescue
    _error -> false
  end

  defp comparable_without_constant_backfills(ops) do
    ops
    |> Enum.map(&without_constant_backfill/1)
    |> HistoryCheck.comparable_ops()
  end

  # The op with its constant backfills taken out of its options and changes, where an op carries
  # them (see Hologram.Migration.Value.fetch_backfill/1). A computed one is a Value struct, which
  # stays.
  defp without_constant_backfill(op) do
    if Value.fetch_backfill(op) == :error do
      op
    else
      op
      |> drop_constant_backfill(:opts)
      |> drop_constant_backfill(:changes)
    end
  end

  defp drop_constant_backfill(op, key) do
    case op do
      %{^key => %{backfill: backfill} = options} when not is_struct(backfill, Value) ->
        %{op | key => Map.delete(options, :backfill)}

      %{^key => options} when is_list(options) ->
        if List.improper?(options),
          do: op,
          else: %{op | key => Enum.reject(options, &constant_backfill?/1)}

      _op ->
        op
    end
  end

  defp constant_backfill?({:backfill, %Value{}}), do: false

  defp constant_backfill?({:backfill, _constant}), do: true

  defp constant_backfill?(_option), do: false

  # The draft finalized: the migration holds the applied draft's ops, which the database ran already,
  # so its row is written as though it ran.
  defp record_finalized(migration, migrations, applied, context) do
    post_model =
      migrations
      |> fold_applied(applied)
      |> Model.fold(migration.ops)

    {:ok, :ok} =
      Connection.transaction(fn ->
        Migrator.record_applied(
          migration,
          DateTime.utc_now(:microsecond),
          context.hologram_version,
          post_model
        )

        Migrator.delete_draft_row()
      end)

    Logger.info(
      "Hologram: recorded the migration #{migration.path} as applied - the dev database " <>
        "applied its ops as the migration draft"
    )
  rescue
    error -> {:error, "recording the finalized migration draft in the dev database failed", error}
  end

  # The marker, the applied migrations and the draft row, read from one snapshot: a run committing
  # between two of the reads would pair a migration pending in one with the draft the run applied
  # after it in the next, a database out of step that no state of it ever was.
  defp read_applied do
    {:ok, applied} =
      Connection.snapshot(fn ->
        marker = SchemaReconciler.read_marker()

        if marker != nil and marker.managed_by == "reconciliation" do
          :rebuild_needed
        else
          {ModelHistory.fetch_migrations(), Migrator.draft_row()}
        end
      end)

    applied
  end

  defp refresh_on_session(migrations, model, context) do
    Connection.with_timeout(:infinity, fn ->
      Migrator.with_migration_connection(fn -> refresh_with_lock(migrations, model, context) end)
    end)
  end

  defp refresh_with_lock(migrations, model, context) do
    Migrator.with_migration_lock(fn -> refresh_locked(migrations, model, context) end)
  end

  # Returns :ok, or {:error, what failed, the exception} for its caller to log or report.
  defp refresh_locked(migrations, model, context) do
    marker = SchemaReconciler.read_marker()

    if marker != nil and marker.managed_by == "migrations" do
      recorded = ModelHistory.fetch_migrations()
      applied = MapSet.new(recorded, & &1.version)
      pending = Migrator.pending(migrations, applied)
      applied_draft = Migrator.draft_row()

      result =
        cond do
          pending == [] or history_changed?(recorded, migrations, context) ->
            :ok

          applied_draft == nil ->
            apply_finalized(migrations, applied, pending, context)

          adoptable?(
            pending,
            applied_draft,
            applied,
            fn -> fold_applied(migrations, applied) end,
            context
          ) ->
            record_finalized(hd(pending), migrations, applied, context)

          true ->
            :ok
        end

      ModelHistory.record_model(model, context.hologram_version)

      result
    else
      :ok
    end
  end

  # The draft as it was goes back in place of the compacted text, unless draft.ex was saved since.
  # The compacted text is moved aside too before it's checked, and the draft put back where no file
  # is, so a save at any point stays.
  defp restore_uncompacted(draft, compacted_source, reason, opts) do
    path = draft_path(opts)
    aside_path = compacting_path(opts)
    compacted_path = compacted_path(opts)

    case File.rename(path, compacted_path) do
      :ok ->
        if File.read(compacted_path) == {:ok, compacted_source} do
          File.rm(compacted_path)
          Generator.put_back_draft(aside_path, path)
          Generator.compile_draft(path)
          uncompacted(draft, reason, opts)
        else
          Generator.put_back_draft(compacted_path, path)
          File.rm(aside_path)
          saved_while_compacting(draft, path)
        end

      {:error, _reason} ->
        Generator.put_back_draft(aside_path, path)
        uncompacted(draft, reason, opts)
    end
  end

  # Given a plan, a run that was done or had nothing to do converges it (see converge_plan/2).
  defp run_and_converge(step, migrations, draft, model, context, opts) do
    result = run_on_session(step, migrations, draft, model, context, opts)

    if result in [:done, :nothing_to_do] and Keyword.has_key?(opts, :plan) do
      converge_after_run(opts[:plan], migrations)
    end

    result
  end

  # A raise, a throw or an exit inside, like the session's when PostgreSQL restarts, ends the run
  # as failed.
  # An exit signal stopping the caller isn't caught here: with_exits_trapped/1 acts on it after.
  defp run_on_session(step, migrations, draft, model, context, opts) do
    # The stamp of the status stored as the run starts, before it waits for its session, unless the
    # caller gave the one stored when it read the model, so the run's first store can tell a live
    # reload pass stored one since (see held_run_status/5).
    opts = Keyword.put_new_lazy(opts, :status_stamp, &status_stamp/0)

    context =
      if Keyword.has_key?(opts, :format),
        do: Map.put_new(context, :format, opts[:format]),
        else: context

    Connection.with_timeout(:infinity, fn ->
      Migrator.with_migration_connection(fn ->
        run_with_generator_key(step, migrations, draft, model, context, opts)
      end)
    end)
  rescue
    error -> {:failed, error_message(error)}
  catch
    :exit, reason -> {:failed, error_message(reason)}
    :throw, value -> {:failed, "uncaught throw: #{inspect(value)}"}
  end

  defp run_with_generator_key(step, migrations, draft, model, context, opts) do
    if take_generator_key?() do
      step.(migrations, draft, model, context, opts)
    else
      {:failed, "another run is already working on the dev database"}
    end
  end

  # Past the generator key: a step returning something else than what lets the run go on ends it
  # with that, and one that raises ends it with the reason (see run/5). draft.ex is checked again
  # after the draft's ops apply, which can take a while, so a save meanwhile gets no sections.
  defp run_generator(migrations, draft, model, context, opts) do
    with {:applied, applied?} <- apply_draft_steps(migrations, draft, model, context, opts),
         :ok <- draft_file_compiled(draft, opts) do
      migrations
      |> Generator.amend(draft, model, opts)
      |> finish_run(applied?, migrations, draft, model, context, opts)
    else
      {:in_step, stamp} ->
        model
        |> repair_in_run!(stamp, {migrations, draft, context})
        |> repaired_run_result()

      result ->
        result
    end
  end

  defp run_refresh(migrations, model, context) do
    case Migrator.with_migration_lock(fn -> refresh_locked(migrations, model, context) end) do
      :ok -> :ok
      {:error, _what, error} -> {:failed, error_message(error)}
    end
  end

  # A run that a live reload pass superseded since it started, under the given stamp, applies no
  # finalized migration of the older model it read: checked under the migration lock, which the
  # pass's own refresh takes after it stores its status, so the pass's model decides what applies.
  # held_run_status/5 then fails the run, or returns the pass's status.
  defp run_refresh(migrations, model, context, start_stamp) do
    refreshed =
      Migrator.with_migration_lock(fn ->
        if superseded?(model, start_stamp),
          do: :ok,
          else: refresh_locked(migrations, model, context)
      end)

    case refreshed do
      :ok -> :ok
      {:error, _what, error} -> {:failed, error_message(error)}
    end
  end

  # Computes the status and stores it as hold_status/2 does, under the status lock.
  defp held_status(migrations, draft, model, context) do
    with_status_lock(fn ->
      migrations
      |> compute_status(draft, model, context)
      |> hold_status(model)
    end)
  end

  # Computes the status and stores it as held_status/4 does, unless a live reload pass stored one
  # computed against another model since the run started, under the given stamp: that model is
  # newer than the one the run read at its start, as a run waits for the pass of the model it reads
  # (see Hologram.LiveReload.await_model/0), so the pass's status stands, and a pass that computed
  # in step repairs the indexes itself. An in-step status comes with no stamp then, and the run
  # repairs nothing (see repair_in_run!/3), and a mismatch fails the run rather than apply draft ops
  # for the older model.
  defp held_run_status(migrations, draft, model, context, start_stamp) do
    with_status_lock(fn ->
      status = compute_status(migrations, draft, model, context)

      cond do
        not superseded?(model, start_stamp) ->
          hold_status(status, model)

        status == :in_step ->
          {:in_step, nil}

        status == :mismatch ->
          {:failed,
           "the data model changed while the run waited for the dev database - run it again"}

        true ->
          status
      end
    end)
  end

  # Computes the status and stores it as status/4 does, unless the stored status was computed
  # against another model, as by a live reload pass for a newer one (see leave_status/4). Returns
  # the computed status.
  defp run_status(migrations, draft, model, context) do
    with_status_lock(fn ->
      status = compute_status(migrations, draft, model, context)

      if stored_for?(model) do
        put_status(status, model)
      end

      status
    end)
  end

  # Stores the given status computed against the given model, and returns it - but an in-step one
  # is stored as a mismatch, and returned with the stamp it's stored under, until the repair of the
  # indexes the model derives succeeds (see store_held/2): an earlier apply can have committed
  # its rows and left an index unbuilt, and requests stay paused rather than run without it.
  defp hold_status(:in_step, model), do: {:in_step, put_status(:mismatch, model)}

  defp hold_status(status, model) do
    put_status(status, model)
    status
  end

  # Stores the given status computed against the given model, and returns the stamp it's stored
  # under.
  defp put_status(status, model) do
    stamp = make_ref()

    :persistent_term.put(@status_model_key, :erlang.phash2(model))
    :persistent_term.put(@status_stamp_key, stamp)
    :persistent_term.put(@status_key, status)

    stamp
  end

  # A run that ends in step repairs the indexes the model derives, as the boot does: an index the
  # tail of an earlier apply left unbuilt, after the draft row or the migration's row committed,
  # is built now rather than at the next boot, as once the rows repeating its key are fixed. A
  # repair that raises or exits fails the run, saying why, and leaves the mismatch the status was
  # held as stored: the dev server's notice stays, rather than reload as if nothing failed, and the
  # next run repairs again. A run whose status a live reload pass superseded holds no stamp (see
  # held_run_status/5), and leaves the repair to the pass. Nor does one the database is no longer in
  # step with past the wait for the migration lock, which stores the status it finds instead (see
  # locked_status/2). Returns the status it found under the lock, :in_step when it repaired.
  defp repair_in_run!(_model, nil, _status_args), do: :in_step

  defp repair_in_run!(model, stamp, status_args) do
    Migrator.with_migration_lock(fn ->
      status = locked_status(model, status_args)

      if status == :in_step do
        repair_indexes!(model)
      end

      store_held(stamp, status)

      status
    end)
  end

  # What a run that found the database in step before the migration lock returns, given the status
  # repair_in_run!/3 found under it: nothing to do when it's still in step, and the status the
  # database has otherwise, as one found before the lock is returned, but a mismatch fails the run,
  # as the draft ops it would apply weren't worked out against it.
  defp repaired_run_result(:in_step), do: :nothing_to_do

  defp repaired_run_result(:mismatch) do
    {:failed, "the dev database changed while the run waited for it - run it again"}
  end

  defp repaired_run_result(status), do: status

  defp repair_on_session(model, stamp, status_args) do
    Connection.with_timeout(:infinity, fn ->
      Migrator.with_migration_connection(fn -> repair_with_lock(model, stamp, status_args) end)
    end)
  end

  defp repair_with_lock(model, stamp, status_args) do
    Migrator.with_migration_lock(fn -> repair_logged(model, stamp, status_args) end)
  end

  # A migration that replaced a unique key and stopped before its tail dropped the old key's index
  # leaves that index enforcing the old rules, so it goes once the repair built the replacement.
  defp repair_indexes!(model) do
    mapping = Mapper.derive_from_model!(model)

    Migrator.repair_indexes(mapping)
    Migrator.drop_retired_indexes(mapping)
  end

  # The status of the database under the migration lock, computed again from the given finalized
  # migrations, draft and context against what it applied, or :in_step when they're nil, as the
  # caller held the lock since it computed the status. Another process can apply a migration while
  # the repair waits for the lock, as one removing an index the model derives, and repairing the
  # model's indexes then would build it back.
  defp locked_status(_model, nil), do: :in_step

  defp locked_status(model, {migrations, draft, context}) do
    compute_status(migrations, draft, model, context)
  end

  # Returns the status the repair leaves, the one the database has when it's no longer in step with
  # the model (see locked_status/2), stored in place of the held mismatch. A repair that raises
  # leaves the database without an index the model derives, so it leaves the mismatch the status
  # was held as stored, as a run's does (see repair_in_run!/3): requests stay paused rather than run
  # without the index, and the next run, reload or boot repairs again.
  defp repair_logged(model, stamp, status_args) do
    case locked_status(model, status_args) do
      :in_step ->
        repair_indexes!(model)
        store_held(stamp, :in_step)

        :in_step

      status ->
        store_held(stamp, status)

        status
    end
  rescue
    error ->
      Logger.error(
        "Hologram: repairing the indexes of the dev database failed: " <> Exception.message(error)
      )

      :mismatch
  end

  defp produces?(migrations, draft_ops, model) do
    migrations
    |> Enum.map(& &1.ops)
    |> Enum.concat([draft_ops])
    |> Enum.reduce(Model.empty(), &Model.fold(&2, &1)) == model
  rescue
    _error -> false
  end

  # A draft moved aside by a compaction that stopped before it put it back, as when the VM was
  # killed midway, is the only copy of the draft. So can a draft.ex.compacted be, holding a save
  # restore_uncompacted/4 moved aside, and the compacted text is written there only where no file is.
  # So is a draft a finalize moved aside and didn't put back (see Generator.finalize_draft/4), which
  # goes back in place of no draft.ex, unless the finalize wrote the migration it became.
  #
  # Beside the compacted draft.ex, the draft moved aside is the one the dev database applied until
  # the compacted draft is recorded, and nothing here tells which it is: the check runs before a
  # reset too, with no database to read. A run with the compacted draft where it isn't the one
  # recorded finds the database out of step, and changes nothing.
  defp stranded_draft(opts) do
    aside_path = compacting_path(opts)
    compacted_path = compacted_path(opts)

    finalizing_path =
      opts
      |> draft_path()
      |> Generator.finalizing_path()

    cond do
      File.exists?(finalizing_path) and not draft_exists?(opts) ->
        {:failed,
         "#{Path.relative_to_cwd(finalizing_path)} is a draft a finalize moved aside and didn't " <>
           "put back - rename it to draft.ex and run again, or delete it if " <>
           "#{Path.relative_to_cwd(opts[:dir])} holds the finalized migration it became"}

      File.exists?(finalizing_path) ->
        {:failed,
         "#{Path.relative_to_cwd(finalizing_path)} is a draft a finalize moved aside and didn't " <>
           "put back - keep what you need from it, delete it and run again"}

      File.exists?(aside_path) and not draft_exists?(opts) ->
        {:failed,
         "#{Path.relative_to_cwd(aside_path)} is a draft a run moved aside to compact it and " <>
           "didn't put back - rename it to draft.ex and run again"}

      File.exists?(aside_path) ->
        {:failed,
         "#{Path.relative_to_cwd(aside_path)} is the draft a run compacted into draft.ex, and the " <>
           "run stopped before it finished, so the dev database may hold either of the two - move " <>
           "#{Path.relative_to_cwd(aside_path)} out of #{Path.relative_to_cwd(opts[:dir])} and " <>
           "run again, then delete it, unless the run says the dev database is out of step: " <>
           "then put it back as draft.ex in place of the compacted draft and run again"}

      File.exists?(compacted_path) ->
        {:failed,
         "#{Path.relative_to_cwd(compacted_path)} is a file a run compacting the draft left " <>
           "behind - keep what you need from it, delete it and run again"}

      true ->
        :ok
    end
  end

  defp saved_while_compacting(draft, path) do
    Logger.warning(
      "Hologram: #{Path.relative_to_cwd(path)} was saved while the run applied it, so it stays as " <>
        "saved, not compacted - run again to apply it"
    )

    draft
  end

  # Stores the given status a repair leaves, :in_step once it succeeded, in place of the mismatch it
  # was held as under the given stamp (see hold_status/2), unless a status was stored since.
  defp store_held(stamp, status) do
    with_status_lock(fn ->
      if :persistent_term.get(@status_stamp_key, nil) == stamp do
        :persistent_term.put(@status_key, status)
      end
    end)
  end

  # The stamp of the stored status, nil when none was stored.
  defp status_stamp, do: :persistent_term.get(@status_stamp_key, nil)

  # Whether the stored status was computed against the given model.
  # Whether a status computed against another model was stored since the given stamp's.
  defp superseded?(model, start_stamp) do
    status_stamp() != start_stamp and not stored_for?(model)
  end

  defp stored_for?(model) do
    :persistent_term.get(@status_model_key, nil) == :erlang.phash2(model)
  end

  defp take_generator_key? do
    {:ok, %{rows: [[taken?]]}} =
      Connection.query("SELECT pg_try_advisory_lock($1)", [@generator_lock_key])

    taken?
  end

  defp uncompacted(draft, reason, opts) do
    Logger.warning(
      "Hologram: compacting #{Path.relative_to_cwd(draft_path(opts))} failed, so it stays as " <>
        "written: " <> error_message(reason)
    )

    draft
  end

  # Writes the text to a new file at the path, unless draft.ex was saved there after it was moved
  # aside to the given path. The text is written to a file of its own first and moved in where no
  # file is, so a write failing midway leaves its remains only in that file.
  defp write_new_file(path, text, aside_path, opts) do
    written_path = compacted_path(opts)

    case File.write(written_path, text, [:exclusive]) do
      :ok ->
        move_in_written(written_path, path, aside_path)

      {:error, reason} ->
        if reason != :eexist, do: File.rm(written_path)
        Generator.put_back_draft(aside_path, path)

        raise File.Error, reason: reason, action: "write to file", path: written_path
    end
  end

  defp move_in_written(written_path, path, aside_path) do
    case Generator.move_where_free(written_path, path) do
      :ok ->
        :ok

      {:error, :eexist} ->
        File.rm(written_path)
        :saved_after

      # draft.ex holds the compacted text, shared with the written file or copied from it, so
      # neither goes, and the draft stays aside for the next run to refuse on.
      {:error, {kept, reason}} when kept in [:linked, :copied] ->
        raise File.Error, reason: reason, action: "remove file", path: written_path

      {:error, reason} ->
        File.rm(written_path)
        Generator.put_back_draft(aside_path, path)

        raise File.Error, reason: reason, action: "write to file", path: path
    end
  end

  # The session Hologram.Migrator.with_migration_connection/1 opens is linked to its caller, so a
  # session that exits, as when PostgreSQL restarts, would take the caller down with it. On live
  # reload that's the reload task, which then reports nothing, where the reload promises a compile
  # error (see Hologram.LiveReload.reload_database/2). Trapped, the exit arrives as a message, and
  # the call that finds the session gone raises or exits in the caller. The boot runs in its
  # supervisor, which traps exits already.
  defp with_exits_trapped(fun) do
    {:links, earlier_links} = Process.info(self(), :links)
    trapping? = Process.flag(:trap_exit, true)

    try do
      fun.()
    after
      if not trapping? do
        Process.flag(:trap_exit, false)
        drop_trapped_exits(earlier_links)
      end
    end
  end

  # Serializes the status computations of this node with their stores, so the status stored last is
  # the one computed last: one computed before a run's own, and stored after it, would replace what
  # the run left with what the database was before. And a run's check of the model the stored status
  # was computed against, its computation and its store are one step against a live reload pass's.
  defp with_status_lock(fun) do
    :global.trans({@status_key, self()}, fun, [node()])
  end
end
