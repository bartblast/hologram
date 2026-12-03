# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Sync.Lens.Related.Module2 do
  use Hologram.Entity

  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module4
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module6

  attribute :city, :string, optional: true
  attribute :open, :boolean, default: true

  relationship :members, [Module6], inverse: place
  relationship :region, Module4, optional: true

  allow :read, when: open == true
  allow :read, when: any(member <- members, member.user_id == user_id())
end
