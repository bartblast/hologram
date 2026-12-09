defmodule HologramClusterTests.SyncPage do
  use Hologram.Page

  alias HologramClusterTests.Components.FirstTickets
  alias HologramClusterTests.Components.LentShelves
  alias HologramClusterTests.Components.SyncedItems
  alias HologramClusterTests.Components.SyncedTrips

  route "/sync"

  layout HologramClusterTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <SyncedItems cid="synced_items" />
    <SyncedTrips cid="synced_trips" />
    <FirstTickets cid="first_tickets" />
    <LentShelves cid="lent_shelves" />
    """
  end
end
