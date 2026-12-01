# credo:disable-for-this-file Credo.Check.Readability.Specs
# A job type whose rules read who the job runs as, the value the enqueue stamps. Its attribute has a
# limit a create can break.
defmodule Hologram.Test.Fixtures.Job.Module4 do
  use Hologram.Job

  attribute :label, :string, max_length: 3, optional: true

  allow :create, when: actor_kind == :user
  allow :read, when: actor_kind == :user

  @impl Hologram.Job
  def run(_job), do: :ok
end
