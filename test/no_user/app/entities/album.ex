defmodule HologramNoUserTests.Entities.Album do
  use Hologram.Entity

  alias HologramNoUserTests.Entities.Track

  attribute :title, :string

  relationship :tracks, [Track], inverse: album

  allow :read
  allow :update, when: any(track <- tracks, track.draft == true)
end
