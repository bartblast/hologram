# credo:disable-for-this-file Credo.Check.Readability.Specs
# A job type whose rules read who the job runs as, the value the enqueue stamps, and whose delete is
# refused while it runs. Its attribute has a limit a create can break.
defmodule Hologram.Test.Fixtures.Job.Module4 do
  use Hologram.Job

  attribute :label, :string, max_length: 3, optional: true

  allow :create, when: actor_kind == :user
  allow :delete, when: status != :running
  allow :read, when: actor_kind == :user

  @impl Hologram.Job
  def run(_job), do: :ok
end
