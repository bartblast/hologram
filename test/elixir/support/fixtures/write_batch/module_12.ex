# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.WriteBatch.Module12 do
  use Hologram.Entity

  alias Hologram.Test.Fixtures.Entity.Module14

  attribute :city, :string, max_length: 8, optional: true
  attribute :label, :string, optional: true
  attribute :open, :boolean, default: true

  relationship :area, __MODULE__, optional: true
  relationship :helpers, [Module14]
  relationship :keeper, Module14, optional: true

  allow :create
  allow :read, when: open == true
  allow :update
end
