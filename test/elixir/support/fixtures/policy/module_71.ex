# credo:disable-for-this-file Credo.Check.Readability.Specs
# An eager type with a value computed from the rows of a lazy one, which only a role may read.
defmodule Hologram.Test.Fixtures.Policy.Module71 do
  use Hologram.Entity

  alias Hologram.Test.Fixtures.Policy.Module72

  relationship :items, [Module72], inverse: box

  derived :item_count, :integer, fn items -> count(items) end

  allow :read
end
