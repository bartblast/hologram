defmodule HologramNoUserTests.Entities.Track do
  use Hologram.Entity

  alias HologramNoUserTests.Entities.Album

  attribute :draft, :boolean, default: false

  relationship :album, Album

  # A browser answers a rule reading tracks from the tracks it holds, so it has to be sent them.
  allow :read
end
