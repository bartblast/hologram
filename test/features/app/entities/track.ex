defmodule HologramFeatureTests.Entities.Track do
  use Hologram.Entity

  alias HologramFeatureTests.Entities.Album

  attribute :title, :string

  relationship :album, Album

  allow :create
  allow :delete
  allow :read
  allow :update
end
