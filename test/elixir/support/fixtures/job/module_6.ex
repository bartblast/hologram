# credo:disable-for-this-file Credo.Check.Readability.Specs
# A job type whose rules reach through the user it runs as: to an attribute of the user, to a derived
# field that reads the user, and to the user's own rules.
defmodule Hologram.Test.Fixtures.Job.Module6 do
  use Hologram.Job

  attribute :label, :string, optional: true

  derived :actor_email, :string, fn actor -> actor.email end

  allow :create, when: actor.email == "allowed@example.com"
  allow :delete, when: actor_email == "deletable@example.com"
  allow :read, when: actor.email == "shared@example.com"
  allow :read, via: actor

  @impl Hologram.Job
  def run(_job), do: :ok
end
