defmodule HologramClusterTests.Entities.Contact do
  use Hologram.Entity

  attribute :display_name, :string
  attribute :manager_name, :string, optional: true

  relationship :manager, HologramClusterTests.Entities.Contact, optional: true

  # Anyone may write and read one, for the tests that post a batch of writes.
  allow :create
  allow :delete
  allow :read
  allow :update
end
