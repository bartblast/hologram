defmodule HologramFeatureTests.Jobs.OpenRun do
  use Hologram.Job, max_attempts: 1

  attribute :label, :string

  allow :create
  allow :delete

  # Open to anyone, so a visitor reads the row of a job they created, which has no actor to match.
  allow :read

  @impl Hologram.Job
  def run(_job), do: :ok
end
