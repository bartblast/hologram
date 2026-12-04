# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Sync.Lens.Related.Module6 do
  use Hologram.Entity

  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Sync.Lens.Related.Module2

  relationship :place, Module2
  relationship :user, Module14

  allow :read
end
