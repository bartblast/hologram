# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.WriteBatch.Module11 do
  use Hologram.Entity

  alias Hologram.Test.Fixtures.WriteBatch.Module9

  attribute :relationship, :string, optional: true

  relationship :places, [Module9]

  allow :read
  allow :update
end
