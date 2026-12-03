# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Sync.Lens.Related.Module1 do
  use Hologram.Entity

  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module2
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module3

  attribute :name, :string, optional: true
  attribute :open, :boolean, default: true

  relationship :children, [__MODULE__], inverse: parent
  relationship :parent, __MODULE__, optional: true
  relationship :place, Module2, optional: true
  relationship :tags, [Module3]

  allow :read, when: open == true
end
