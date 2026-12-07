defmodule Hologram.Migrator.Dev do
  @moduledoc false

  # The dev database follows the finalized migrations and the migration draft. This module builds
  # it from the finalized migrations at boot and on live reload, tells whether it matches the code,
  # and keeps the answer for the parts of the dev server that ask without a database read of their
  # own. The draft applies only through mix holo.gen.migration, never here: the finalized
  # migrations are what production runs at boot.

  require Logger

  alias Hologram.DB
  alias Hologram.DB.Connection
  alias Hologram.DB.IndexBuilder
  alias Hologram.DB.IndexPlan
  alias Hologram.DB.Mapper
  alias Hologram.DB.ModelHistory
  alias Hologram.DB.SchemaReconciler
  alias Hologram.Entity.Model
  alias Hologram.Migration.HistoryCheck
  alias Hologram.Migration.Loader
  alias Hologram.Migrator

  @plan_key {__MODULE__, :plan}

  @status_key {__MODULE__, :status}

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
  indexes the model derives (see `Hologram.Migrator.repair_indexes/1`), and a repair that raises is
  logged as an error. A database schema reconciliation manages is left as it is, `:rebuild_needed`.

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
  Converges the given index plan's indexes on the connected dev database (see
  `Hologram.DB.IndexBuilder.converge/3`) when its stored status (see `stored_status/0`) is `:in_step`
  and the plan differs from the one it last converged to, and stores the plan. Returns :ok. The
  given migrations are the app's finalized ones.

  On a session of its own with no statement timeout, as the index builder runs, and with no pause
  between the steps: dev is one node, and live reload reports done only once the indexes stand. A
  database out of step is skipped, since its tables need not be the ones the plan indexes. A step
  that fails is logged as an error, and the plan left unstored for the next boot or reload.

  The session is linked to the caller, but its exit, as when PostgreSQL restarts midway, doesn't
  take the caller down: the call that finds the session gone raises or exits in the caller.
  """
  @spec converge_plan(%{String.t() => %{String.t() => map}}, list(%{atom => any})) :: :ok
  def converge_plan(plan, migrations) do
    if stored_status() == :in_step and plan != :persistent_term.get(@plan_key, nil) do
      with_exits_trapped(fn -> converge_and_store(plan, migrations) end)
    end

    :ok
  end

  @doc """
  Applies the given finalized migrations, ordered by version, to the connected dev database when
  it applied no migration draft (see `Hologram.Migrator.draft_row/0`), and records the given data
  model (see `Hologram.DB.ModelHistory`). Returns :ok.

  On a session of its own, under the migration lock. A database that applied a draft gets nothing
  applied, since a finalized migration it hasn't applied beside a draft is out of step (see
  `status/4`) - except the draft finalized: the one pending migration holds the applied draft's
  ops, so it's recorded as applied, from the ops the database applied as the draft, without
  running it, and the draft row deleted, in one transaction. A database that applied a migration
  the code doesn't have, or a migration file edited since, gets nothing applied either, being out
  of step too. Nor does one schema reconciliation manages.

  The session is linked to the caller, but its exit, as when PostgreSQL restarts midway, doesn't
  take the caller down: the call that finds the session gone raises or exits in the caller.

  A migration that fails to render or apply is logged as an error. A render failure applies none
  of them, and an apply failure keeps the ones before it applied (see
  `Hologram.Migrator.apply_pending/3`). The status then says `:mismatch`, and mix
  holo.gen.migration reports the error.
  """
  @spec refresh!(list(%{atom => any}), %{atom => any}, %{atom => any}) :: :ok
  def refresh!(migrations, model, context) do
    with_exits_trapped(fn -> refresh_on_session(migrations, model, context) end)
  end

  @doc """
  Returns whether the connected dev database matches the given finalized migrations, ordered by
  version, the given migration draft (see `Hologram.Migration.Loader.draft/0`), or nil for none, and
  the given data model, and stores the answer for `stored_status/0`. Only reads the database. The
  context carries the running :hologram_version.

    * `:rebuild_needed` - its marker says schema reconciliation manages it, which built it from the
      data model rather than the migrations
    * `:out_of_step` - it ran something the code no longer holds, which only a reset undoes: a
      finalized migration the code doesn't have, a migration file edited since it ran, a draft
      (see `Hologram.Migrator.draft_row/0`) the draft no longer begins with (no draft counts as
      one with no ops), or a draft beside a finalized migration it hasn't applied, like one a
      teammate merged or another branch's. The one such migration holding the very ops of the
      applied draft is the draft finalized, which isn't out of step
    * `:mismatch` - what `mix holo.gen.migration` brings in step: finalized migrations it hasn't
      applied, the draft finalized, a draft with unanswered questions or with ops past the ones it
      applied, or a data model the finalized migrations and the draft don't produce, folding them
      raising included
    * `:in_step` - none of the above

  The ops are compared as `Hologram.Migration.HistoryCheck.comparable_ops/1` compares them, so an
  edit to the code of an Elixir fn in an op the database applied from the draft isn't seen.
  """
  @spec status(list(%{atom => any}), %{atom => any} | nil, %{atom => any}, %{atom => any}) ::
          status
  def status(migrations, draft, model, context) do
    status = compute_status(migrations, draft, model, context)
    :persistent_term.put(@status_key, status)

    status
  end

  @doc """
  Returns the status `status/4` last stored, or `:in_step` when it stored none, as for an app with no
  data model, whose dev database nothing computes it for.
  """
  @spec stored_status() :: status
  def stored_status do
    :persistent_term.get(@status_key, :in_step)
  end

  defp apply_finalized(migrations, applied, pending, context) do
    pre_model = fold_applied(migrations, applied)

    Migrator.apply_pending(pending, pre_model, context)
  rescue
    error ->
      Logger.error(
        "Hologram: applying the migrations to the dev database failed - run " <>
          "mix holo.gen.migration to see what to do: " <> Exception.message(error)
      )
  end

  defp boot_locked(migrations, draft, model, context) do
    {:ok, upgraded} = Connection.transaction(fn -> claim_and_upgrade(context) end)

    if upgraded != :rebuild_needed do
      SchemaReconciler.log_system_upgrades(upgraded)
      refresh_locked(migrations, model, context)
    end

    status = status(migrations, draft, model, context)

    if status == :in_step do
      repair_indexes(model)
    end

    status
  end

  defp claim_and_upgrade(context) do
    case Migrator.ensure_managed!(context) do
      :rebuild_needed -> :rebuild_needed
      _claimed_or_managed -> SchemaReconciler.upgrade_system_tables!(context)
    end
  end

  defp compute_status(migrations, draft, model, context) do
    marker = SchemaReconciler.read_marker()

    if marker != nil and marker.managed_by == "reconciliation" do
      :rebuild_needed
    else
      recorded = ModelHistory.fetch_migrations()
      pending = Migrator.pending(migrations, MapSet.new(recorded, & &1.version))
      applied_draft = Migrator.draft_row()
      draft_ops = if draft, do: draft.ops, else: []

      cond do
        out_of_step?(recorded, migrations, pending, applied_draft, draft_ops, context) ->
          :out_of_step

        in_step?(migrations, pending, applied_draft, draft_ops, model) ->
          :in_step

        true ->
          :mismatch
      end
    end
  end

  # A step that fails, like an index over values too long for it, is logged and the plan left
  # unstored, so the next boot or reload tries it again: the boot never raises on data.
  defp converge_and_store(plan, migrations) do
    outcome =
      Migrator.with_migration_connection(fn ->
        Connection.with_timeout(:infinity, fn ->
          IndexBuilder.converge(plan, migrations, step_pause_ms: 0)
        end)
      end)

    case outcome do
      :ok ->
        :persistent_term.put(@plan_key, plan)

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

  # An exit signal from a process still alive was sent to stop this one, as a supervisor stops its
  # child, so it's acted on as it would have been untrapped. The rest come from sessions gone.
  defp drop_trapped_exits do
    receive do
      {:EXIT, pid, reason} ->
        if reason != :normal and Process.alive?(pid), do: exit(reason)
        drop_trapped_exits()
    after
      0 -> :ok
    end
  end

  # The draft finalized: the one migration the database hasn't applied holds the applied draft's ops.
  defp finalized?([migration], applied_draft) do
    HistoryCheck.comparable_ops(migration.ops) == HistoryCheck.comparable_ops(applied_draft.ops)
  end

  defp finalized?(_pending, _applied_draft), do: false

  defp fold_applied(migrations, applied) do
    migrations
    |> Enum.filter(&MapSet.member?(applied, &1.version))
    |> Enum.reduce(Model.empty(), &Model.fold(&2, &1.ops))
  end

  # A version the database applied that no file holds, or a file edited since it applied.
  defp history_changed?(recorded, migrations, context) do
    known_versions = MapSet.new(migrations, & &1.version)

    Enum.any?(recorded, &(not MapSet.member?(known_versions, &1.version))) or
      recorded
      |> HistoryCheck.changed(migrations, context.hologram_version)
      |> Enum.any?(&match?({:edited, _version, _path}, &1))
  end

  # Past out_of_step?/6, the draft begins with the applied draft's ops, so a draft as long as those is
  # those. A draft with an unanswered question never is in step: produces?/3 folds it, and a resolve!
  # op doesn't fold.
  defp in_step?(migrations, pending, applied_draft, draft_ops, model) do
    applied_count = if applied_draft, do: length(applied_draft.ops), else: 0

    pending == [] and length(draft_ops) == applied_count and
      produces?(migrations, draft_ops, model)
  end

  defp out_of_step?(recorded, migrations, pending, applied_draft, draft_ops, context) do
    history_changed?(recorded, migrations, context) or
      (applied_draft != nil and not finalized?(pending, applied_draft) and
         (pending != [] or not prefix?(applied_draft.ops, draft_ops)))
  end

  defp prefix?(applied_ops, ops) do
    applied_count = length(applied_ops)
    leading_ops = Enum.take(ops, applied_count)

    applied_count <= length(ops) and
      HistoryCheck.comparable_ops(applied_ops) == HistoryCheck.comparable_ops(leading_ops)
  end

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
    error ->
      Logger.error(
        "Hologram: recording the finalized migration draft in the dev database failed - run " <>
          "mix holo.gen.migration to see what to do: " <> Exception.message(error)
      )
  end

  defp refresh_on_session(migrations, model, context) do
    Connection.with_timeout(:infinity, fn ->
      Migrator.with_migration_connection(fn -> refresh_with_lock(migrations, model, context) end)
    end)
  end

  defp refresh_with_lock(migrations, model, context) do
    Migrator.with_migration_lock(fn -> refresh_locked(migrations, model, context) end)
  end

  defp refresh_locked(migrations, model, context) do
    marker = SchemaReconciler.read_marker()

    if marker != nil and marker.managed_by == "migrations" do
      recorded = ModelHistory.fetch_migrations()
      applied = MapSet.new(recorded, & &1.version)
      pending = Migrator.pending(migrations, applied)
      applied_draft = Migrator.draft_row()

      cond do
        pending == [] or history_changed?(recorded, migrations, context) ->
          :ok

        applied_draft == nil ->
          apply_finalized(migrations, applied, pending, context)

        finalized?(pending, applied_draft) ->
          record_finalized(hd(pending), migrations, applied, context)

        true ->
          :ok
      end

      ModelHistory.record_model(model, context.hologram_version)
    end

    :ok
  end

  defp repair_indexes(model) do
    model
    |> Mapper.derive_from_model!()
    |> Migrator.repair_indexes()
  rescue
    error ->
      Logger.error(
        "Hologram: repairing the indexes of the dev database failed: " <> Exception.message(error)
      )
  end

  defp produces?(migrations, draft_ops, model) do
    migrations
    |> Enum.map(& &1.ops)
    |> Enum.concat([draft_ops])
    |> Enum.reduce(Model.empty(), &Model.fold(&2, &1)) == model
  rescue
    _error -> false
  end

  # The session Hologram.Migrator.with_migration_connection/1 opens is linked to its caller, so a
  # session that exits, as when PostgreSQL restarts, would take the caller down with it. On live
  # reload that's the reload task, which then reports nothing, where the reload promises a compile
  # error (see Hologram.LiveReload.reload_database/2). Trapped, the exit arrives as a message, and
  # the call that finds the session gone raises or exits in the caller. The boot runs in its
  # supervisor, which traps exits already.
  defp with_exits_trapped(fun) do
    trapping? = Process.flag(:trap_exit, true)

    try do
      fun.()
    after
      if not trapping? do
        Process.flag(:trap_exit, false)
        drop_trapped_exits()
      end
    end
  end
end
