defmodule Hologram.Migrator.Dev do
  @moduledoc false

  # The dev database follows the finalized migrations and the migration draft. This module tells
  # whether it matches the code, and keeps the answer for the parts of the dev server that ask
  # without a database read of their own.

  alias Hologram.DB.ModelHistory
  alias Hologram.DB.SchemaReconciler
  alias Hologram.Entity.Model
  alias Hologram.Migration.HistoryCheck
  alias Hologram.Migrator

  @status_key {__MODULE__, :status}

  @type status :: :in_step | :mismatch | :out_of_step | :rebuild_needed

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

  # The draft finalized: the one migration the database hasn't applied holds the applied draft's ops.
  defp finalized?([migration], applied_draft) do
    HistoryCheck.comparable_ops(migration.ops) == HistoryCheck.comparable_ops(applied_draft.ops)
  end

  defp finalized?(_pending, _applied_draft), do: false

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

  defp produces?(migrations, draft_ops, model) do
    migrations
    |> Enum.map(& &1.ops)
    |> Enum.concat([draft_ops])
    |> Enum.reduce(Model.empty(), &Model.fold(&2, &1)) == model
  rescue
    _error -> false
  end
end
