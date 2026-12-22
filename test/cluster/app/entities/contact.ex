defmodule HologramClusterTests.Entities.Contact do
  use Hologram.Entity

  attribute :full_name, :string
  attribute :manager_name, :string, optional: true

  relationship :manager, HologramClusterTests.Entities.Contact, optional: true

  # Anyone may read, update and delete one, for the tests that post a batch of writes.
  allow :delete
  allow :read
  allow :update
end
