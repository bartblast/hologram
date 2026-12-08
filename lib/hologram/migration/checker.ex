defmodule Hologram.Migration.Checker do
  @moduledoc false

  alias Hologram.Migration.ShadowVerifier
  alias Hologram.Migrator

  @doc """
  Validates the given migration history and migration draft (see
  `Hologram.Migration.Loader.draft/0`), or nil for none, against the given model: there's no draft,
  no migration still holds resolve! ops, the history folds to the model, and its replay produces
  the model's schema on a scratch database. With the `:dir` option, the migrations directory, a
  draft.ex file there that defines no draft module is refused too, since it's a draft still.

  Returns :ok, or raises naming the first failing check - the draft to finalize, the unanswered
  resolve! ops with their locations, the uncovered model changes, or the schema differences the
  replay leaves.
  """
  @spec check!(list(%{atom => any}), %{atom => any} | nil, %{atom => any}, keyword) :: :ok
  def check!(migrations, draft, current_model, opts \\ []) do
    if draft do
      raise "#{draft.path} is a migration draft - finalize it with " <>
              "mix holo.gen.migration --finalize before merging"
    end

    check_no_draft_file!(opts[:dir])

    # The coverage check refuses an unresolved migration first, naming each unanswered resolve! op.
    Migrator.check_covered!(migrations, current_model)
    ShadowVerifier.verify!(migrations, current_model)

    :ok
  end

  # A draft.ex that compiles to no module, as when its module was renamed or emptied, would pass as
  # no draft, and the next generate would amend it.
  defp check_no_draft_file!(nil), do: :ok

  defp check_no_draft_file!(dir) do
    path = Path.join(dir, "draft.ex")

    if File.exists?(path) do
      raise "#{Path.relative_to_cwd(path)} is a migration draft that defines no draft module - " <>
              "restore its draft module and finalize it with mix holo.gen.migration --finalize, " <>
              "or delete it, before merging"
    end

    :ok
  end
end
