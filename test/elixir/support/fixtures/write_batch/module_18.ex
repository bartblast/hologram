# credo:disable-for-this-file Credo.Check.Readability.Specs
# A note linking other notes by edges, itself included, which anyone may write.
defmodule Hologram.Test.Fixtures.WriteBatch.Module18 do
  use Hologram.Entity

  attribute :title, :string, optional: true

  relationship :links, [__MODULE__]

  allow :create
  allow :delete
  allow :read
  allow :update
end
