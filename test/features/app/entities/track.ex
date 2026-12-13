defmodule HologramFeatureTests.Entities.Track do
  use Hologram.Entity

  alias HologramFeatureTests.Entities.Album

  attribute :tag, :string, optional: true, server_only: true
  attribute :title, :string

  relationship :album, Album

  allow :create
  allow :delete
  allow :read
  allow :update
end
