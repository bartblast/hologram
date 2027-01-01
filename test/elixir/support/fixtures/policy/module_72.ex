# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Policy.Module72 do
  use Hologram.Entity, sync_mode: :lazy

  alias Hologram.Test.Fixtures.Policy.Module71

  relationship :box, Module71, optional: true

  role :viewer

  allow :read, to: :viewer
end
