defmodule Mix.Tasks.Pages.Db.Create do
  @shortdoc "Creates the benchmark's database when it's missing"

  @moduledoc """
  Creates the database the app is configured with when the Postgres server has none yet. Runs
  before `mix phx.server` (see the aliases in mix.exs), since a prod boot without the database
  fails.
  """

  use Mix.Task

  alias HologramPagesBenchmark.Database

  @impl Mix.Task
  def run(_args) do
    Mix.Task.run("app.config")

    Database.ensure!()
  end
end
