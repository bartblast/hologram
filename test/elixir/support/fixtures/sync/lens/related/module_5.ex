# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Sync.Lens.Related.Module5 do
  use Hologram.Entity

  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module1

  attribute :kind, :string, optional: true
  attribute :open, :boolean, default: true

  relationship :trip, Module1, optional: true

  allow :read, when: open == true
end
