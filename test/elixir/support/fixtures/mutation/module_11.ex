# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Mutation.Module11 do
  use Hologram.Entity

  alias Hologram.Test.Fixtures.Mutation.Module9

  attribute :relationship, :string, optional: true

  relationship :places, [Module9]

  allow :read
  allow :update
end
