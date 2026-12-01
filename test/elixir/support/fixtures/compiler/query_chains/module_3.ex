# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.QueryChains.Module3 do
  use Hologram.Entity

  alias Hologram.Test.Fixtures.Entity.Module62, as: LazyEntity

  attribute :label, :string

  relationship :lazy, LazyEntity, optional: true

  allow :read
end
