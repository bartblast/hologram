defmodule Mix.Tasks.Holo.Db.Finalize do
  @shortdoc "Turns the migration draft into a finalized migration"

  @moduledoc """
  Turns the migration draft, `app/migrations/draft.ex`, into a finalized migration, when your
  changes are ready to merge.

      $ mix holo.db.finalize

  The draft compiles only in dev and test builds - any other build refuses it, and
  `mix holo.check.migrations` fails on it. The task first runs what `mix holo.db.migrate` runs,
  and when that leaves the draft in step with the data model and the dev database, it renames
  `draft.ex` after a new version, `<version>.ex`, renames its module from `Draft` to
  `V<version>`, comments and hand-written code kept, and checks that the finalized migrations,
  the new one included, build the data model's schema on a scratch database. A failing check
  puts the draft back as it was. The dev database records the new migration as applied, since
  it applied its ops as the draft.

  The finalized migration comes with a starting test file, `test/migrations/<version>_test.exs`
  in the app's directory, which uses `Hologram.Test.MigrationCase` and holds no tests yet, only
  a comment showing how to write them: `up/2`, `down/2` and, for a migration that should keep
  everything, like a rename, a round trip.

  Finalizing asks no questions: `mix holo.db.migrate` asked them all while it wrote the draft.
  Anything else the run ends with - a question, a failure - is printed as `mix holo.db.migrate`
  prints it, and nothing is finalized.

  The task runs in the dev env only, since it applies the draft to the dev database, and
  refuses while another run, or the dev server's button, is working on the same database.
  """

  use Mix.Task

  alias Hologram.Migrator.Dev
  alias Mix.Tasks.Holo.Db.Migrate

  @doc false
  @impl Mix.Task
  def run(args), do: Migrate.run_step(args, "holo.db.finalize", &Dev.finalize/5)
end
