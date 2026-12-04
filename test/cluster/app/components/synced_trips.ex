defmodule HologramClusterTests.Components.SyncedTrips do
  use Hologram.Component
  use Hologram.DB

  alias HologramClusterTests.Entities.Trip

  # The field exists to give the build a registered query over Trip, as SyncedItems' one does for
  # Item.
  derived :trips, [Trip], &trips_query/0

  def template do
    ~HOLO"""
    <p>Trips: <strong id="trips">{Enum.map_join(@trips, ",", & &1.name)}</strong></p>
    """
  end

  defp trips_query do
    sort(Trip, name)
  end
end
