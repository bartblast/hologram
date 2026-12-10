defmodule HologramFeatureTests.Entities.Album do
  use Hologram.Entity

  attribute :name, :string

  allow :create
  allow :delete
  allow :read
  allow :update
end
