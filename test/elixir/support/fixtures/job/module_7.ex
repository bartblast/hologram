# credo:disable-for-this-file Credo.Check.Readability.Specs
# A job type whose cancel rule reads the status, which anyone may cancel while it's queued and delete
# at any time, and which nobody may read when the server enqueued it.
defmodule Hologram.Test.Fixtures.Job.Module7 do
  use Hologram.Job

  allow :cancel, when: status == :queued
  allow :create
  allow :delete
  allow :read, when: actor_kind == :user

  @impl Hologram.Job
  def run(_job), do: :ok
end
