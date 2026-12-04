# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Mutation.Module13 do
  use Hologram.Entity

  alias Hologram.Test.Fixtures.Mutation.Module12

  attribute :open, :boolean, default: true
  attribute :title, :string, optional: true

  relationship :stop, Module12, optional: true

  allow :create
  allow :read, when: open == true
  allow :update
end
