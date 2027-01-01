# credo:disable-for-this-file Credo.Check.Readability.Specs
# An eager type with a value read off a related row, which is computed from the rows of a lazy type.
defmodule Hologram.Test.Fixtures.Entity.Module72 do
  use Hologram.Entity

  alias Hologram.Test.Fixtures.Entity.Module70

  relationship :box, Module70, optional: true

  derived :box_item_count, :integer, fn box -> box.item_count end

  allow :read
end
