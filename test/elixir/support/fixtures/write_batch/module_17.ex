# credo:disable-for-this-file Credo.Check.Readability.Specs
# A board holding projects (WriteBatch.Module14) by edges, which anyone may write.
defmodule Hologram.Test.Fixtures.WriteBatch.Module17 do
  use Hologram.Entity

  alias Hologram.Test.Fixtures.WriteBatch.Module14

  attribute :name, :string, optional: true

  relationship :projects, [Module14]

  allow :create
  allow :delete
  allow :read
  allow :update
end
