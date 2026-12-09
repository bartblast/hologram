defmodule HologramFeatureTests.Entities.User do
  use Hologram.Entity, user: true

  alias HologramFeatureTests.Jobs.OpenRun

  attribute :email, :string

  relationship :open_runs, [OpenRun], inverse: actor

  allow :read, when: id == user_id()
  allow :update, when: id == user_id()
end
