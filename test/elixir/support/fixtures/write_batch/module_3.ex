# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.WriteBatch.Module3 do
  use Hologram.Entity

  alias Hologram.Test.Fixtures.WriteBatch.Module2

  relationship :b, Module2, optional: true

  allow :read
end
