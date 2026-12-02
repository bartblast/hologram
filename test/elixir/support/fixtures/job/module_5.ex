# credo:disable-for-this-file Credo.Check.Readability.Specs
# A job type whose rules compare the user it runs as with the acting user, and which the user entity
# type has an inverse over. Its derived field reads that user.
defmodule Hologram.Test.Fixtures.Job.Module5 do
  use Hologram.Job

  attribute :label, :string, optional: true

  derived :actor_email, :string, fn actor -> actor.email end

  allow :cancel, when: actor_id == user_id()
  allow :create, when: actor_id == user_id()
  allow :read, when: actor_id == user_id()

  @impl Hologram.Job
  def run(_job), do: :ok
end
