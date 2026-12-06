# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Entity.Module68 do
  use Hologram.Entity

  alias Hologram.Test.Fixtures.Entity.Module1

  attribute :number, :integer, optional: true
  attribute :title, :string, optional: true

  relationship :workspace, Module1, optional: true

  unique [workspace, number], when: number != nil

  allow :create
  allow :read
  allow :update
end
