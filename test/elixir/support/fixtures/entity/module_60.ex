# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Entity.Module60 do
  use Hologram.Entity, sync_mode: :lazy

  alias Hologram.Test.Fixtures.Entity.Module61

  relationship :items, [Module61]

  allow :read
end
