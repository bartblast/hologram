defmodule HologramClusterTests.Entities.Guide do
  use Hologram.Entity

  attribute :name, :string

  # World-readable, as the trips are: a tab is never given a link to a row its user may not read.
  allow :read
end
