defmodule HologramClusterTests.Entities.Address do
  use Hologram.Entity

  attribute :city, :string

  # World-readable, as the trips are: a tab is never given a value of a row its user may not read.
  # Anyone may update one too, as a trip's city an old tab changes is saved here.
  allow :read
  allow :update
end
