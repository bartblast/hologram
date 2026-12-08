defmodule Mix.Tasks.Holo.Check.Migrations do
  @shortdoc "Checks the migration history against the data model"

  @moduledoc """
  Validates the project's migration history against its data model - the gate a CI
  pipeline runs so that a data model change whose migration was never generated cannot
  merge.

      $ mix holo.check.migrations

  The history is the project's migration modules, compiled from `app/migrations/` - the
  task refuses to run when the project does not compile `app/migrations/`.

  Four checks, and any failure exits non-zero: there's no migration draft,
  `app/migrations/draft.ex`, which is finalized with `mix holo.gen.migration --finalize`
  before merging, even one that defines no module, no migration still holds resolve! ops, the history folds to the data
  model, and the replayed history produces the data model's schema on a scratch database.
  """

  use Mix.Task

  alias Hologram.Entity.Model
  alias Hologram.Migration.Checker
  alias Hologram.Migration.Loader
  alias Hologram.Reflection

  @requirements ["app.config"]

  @doc false
  @impl Mix.Task
  def run(_args) do
    model = Model.from_modules(Reflection.list_entities(), Reflection.list_roles())

    # The migrations are read from the compiled modules - the directory is for the refusal when the
    # project does not compile app/migrations/, and for a draft.ex there that defines no module.
    dir = Loader.migrations_dir!()

    Checker.check!(Loader.list!(), Loader.draft(), model, dir: dir)

    print("migrations check passed")
  rescue
    # Exception.message/1 rather than the :message field - Postgrex.Error keeps its detail
    # in :postgres and leaves :message nil, which Mix.raise/1 will not take.
    error in [Hologram.CompileError, Postgrex.Error, RuntimeError] ->
      error
      |> Exception.message()
      |> Mix.raise()
  end

  defp print(output) do
    # credo:disable-for-next-line Credo.Check.Refactor.IoPuts
    IO.puts(output)
  end
end
