# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Entity.Module61 do
  use Hologram.Entity, sync_mode: :lazy

  alias Hologram.Test.Fixtures.Entity.Module60

  relationship :holders, [Module60], inverse: items

  allow :read
end
