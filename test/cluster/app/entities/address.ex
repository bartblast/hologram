defmodule HologramClusterTests.Entities.Address do
  use Hologram.Entity

  attribute :city, :string

  # World-readable, as the trips are: a tab is never given a value of a row its user may not read.
  allow :read
end
