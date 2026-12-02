# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Entity.Module63 do
  use Hologram.Entity, sync_mode: :lazy

  attribute :status, :enum, values: [:draft, :paid, :sent]
  attribute :title, :string

  relationship :parent, __MODULE__, optional: true

  allow :read
end
