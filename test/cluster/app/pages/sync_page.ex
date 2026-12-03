defmodule HologramClusterTests.SyncPage do
  use Hologram.Page

  alias HologramClusterTests.Components.FirstTickets
  alias HologramClusterTests.Components.SyncedItems

  route "/sync"

  layout HologramClusterTests.Components.DefaultLayout

  def template do
    ~HOLO"""
    <SyncedItems cid="synced_items" />
    <FirstTickets cid="first_tickets" />
    """
  end
end
