# credo:disable-for-this-file Credo.Check.Readability.Specs
# A job type any signed-in user may enqueue and read, and a visitor neither.
defmodule Hologram.Test.Fixtures.Job.Module8 do
  use Hologram.Job

  allow :create, when: signed_in()
  allow :read, when: signed_in()

  @impl Hologram.Job
  def run(_job), do: :ok
end
