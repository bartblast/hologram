# credo:disable-for-this-file Credo.Check.Readability.Specs
# Module53's fields without its keys, for tests that write many rows leaving most fields nil.
defmodule Hologram.Test.Fixtures.Entity.Module67 do
  use Hologram.Entity

  alias Hologram.Test.Fixtures.Entity.Module1

  attribute :a, :string, optional: true
  attribute :b, :string, optional: true
  attribute :c, :string, optional: true
  attribute :d, :string, optional: true
  attribute :e, :string, optional: true
  attribute :f, :string, optional: true
  attribute :flag, :boolean, optional: true
  attribute :held_at, :datetime, optional: true
  attribute :kind, :enum, values: [:x, :y], optional: true
  attribute :slug, :string, optional: true, unique: true
  attribute :title, :string, optional: true

  relationship :owner, Module1, optional: true

  allow :create
  allow :read
  allow :update
end
