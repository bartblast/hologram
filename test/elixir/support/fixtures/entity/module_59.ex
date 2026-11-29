# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Entity.Module59 do
  use Hologram.Entity, sync_mode: :lazy

  attribute :name, :string

  allow :read
end
