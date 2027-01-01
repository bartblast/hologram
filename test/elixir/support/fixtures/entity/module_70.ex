# credo:disable-for-this-file Credo.Check.Readability.Specs
# An eager type with a value computed from the rows of a lazy one.
defmodule Hologram.Test.Fixtures.Entity.Module70 do
  use Hologram.Entity

  alias Hologram.Test.Fixtures.Entity.Module71

  attribute :name, :string

  relationship :items, [Module71], inverse: box

  derived :item_count, :integer, fn items -> count(items) end

  allow :read
end
