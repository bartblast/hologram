defmodule Hologram.Migration.Checker do
  @moduledoc false

  alias Hologram.Migration.ShadowVerifier
  alias Hologram.Migrator

  @doc """
  Validates the given migration history and migration draft (see
  `Hologram.Migration.Loader.draft/0`), or nil for none, against the given model: there's no draft,
  no migration still holds resolve! ops, the history folds to the model, and its replay produces
  the model's schema on a scratch database.

  Returns :ok, or raises naming the first failing check - the draft to finalize, the unanswered
  resolve! ops with their locations, the uncovered model changes, or the schema differences the
  replay leaves.
  """
  @spec check!(list(%{atom => any}), %{atom => any} | nil, %{atom => any}) :: :ok
  def check!(migrations, draft, current_model) do
    if draft do
      raise "#{draft.path} is a migration draft - finalize it with " <>
              "mix holo.gen.migration --finalize before merging"
    end

    # The coverage check refuses an unresolved migration first, naming each unanswered resolve! op.
    Migrator.check_covered!(migrations, current_model)
    ShadowVerifier.verify!(migrations, current_model)

    :ok
  end
end
