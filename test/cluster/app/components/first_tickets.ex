defmodule HologramClusterTests.Components.FirstTickets do
  use Hologram.Component
  use Hologram.DB

  alias HologramClusterTests.Entities.Ticket

  prop :status, :atom, default: :open

  # Each reads a lazy type, which a client is sent only once it asks for the field's query.

  derived :by_status, [Ticket], &by_status_query/0

  derived :count_past, :integer, fn status ->
    Ticket
    |> filter(status > ^status)
    |> count()
  end

  derived :tickets, [Ticket], &tickets_query/0

  derived :with_status, [Ticket], fn status -> filter(Ticket, status == ^status) end

  def template do
    ~HOLO"""
    <p>Tickets: <strong id="tickets">{titles(@tickets)}</strong></p>
    <p>By status: <strong id="tickets_by_status">{titles(@by_status)}</strong></p>
    <p>With the status: <strong id="tickets_with_status">{titles(@with_status)}</strong></p>
    <p>Past the status: <strong id="tickets_past_status">{@count_past}</strong></p>
    """
  end

  defp by_status_query do
    Ticket
    |> sort(status)
    |> take(3)
  end

  defp tickets_query do
    Ticket
    |> sort(title)
    |> take(2)
  end

  defp titles(tickets), do: Enum.map_join(tickets, ",", & &1.title)
end
