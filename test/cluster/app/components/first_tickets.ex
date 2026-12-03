defmodule HologramClusterTests.Components.FirstTickets do
  use Hologram.Component
  use Hologram.DB

  alias HologramClusterTests.Entities.Ticket

  # A page of a lazy type, which a client is sent only once it asks for this field's query.
  derived :tickets, [Ticket], &tickets_query/0

  def template do
    ~HOLO"""
    <p>Tickets: <strong id="tickets">{Enum.map_join(@tickets, ",", & &1.title)}</strong></p>
    """
  end

  defp tickets_query do
    Ticket
    |> sort(title)
    |> take(2)
  end
end
