# credo:disable-for-this-file Credo.Check.Readability.Specs
# A project its tasks (WriteBatch.Module15) and boards (WriteBatch.Module17) point at, which anyone
# may write.
defmodule Hologram.Test.Fixtures.WriteBatch.Module14 do
  use Hologram.Entity

  attribute :name, :string, optional: true

  allow :create
  allow :delete
  allow :read
  allow :update
end
