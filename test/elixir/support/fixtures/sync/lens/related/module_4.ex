# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Sync.Lens.Related.Module4 do
  use Hologram.Entity

  attribute :name, :string, optional: true
  attribute :open, :boolean, default: true

  allow :read, when: open == true
end
