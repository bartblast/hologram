# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Entity.Module71 do
  use Hologram.Entity, sync_mode: :lazy

  alias Hologram.Test.Fixtures.Entity.Module70

  relationship :box, Module70, optional: true

  allow :read
end
