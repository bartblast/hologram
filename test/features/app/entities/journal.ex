defmodule HologramFeatureTests.Entities.Journal do
  use Hologram.Entity

  attribute :notes, :string
  attribute :title, :string

  allow :read
  allow :update
end
