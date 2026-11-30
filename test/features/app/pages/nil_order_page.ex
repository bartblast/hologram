defmodule HologramFeatureTests.NilOrderPage do
  use Hologram.Page
  use Hologram.DB

  alias HologramFeatureTests.Entities.Event

  route "/nil-order"

  layout HologramFeatureTests.Components.DefaultLayout

  # The newest two days, which the server renders from Postgres.
  derived :top_days, [Event], fn -> top_days_query() end

  # Every event, so the browser's own database holds the undated ones too.
  derived :events, [Event], fn -> sort(Event, name) end

  state :local_top_days, :string

  def init(_params, component, _server) do
    put_state(component, :local_top_days, "unread")
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="read_top_days"> Read top days </button>
    </p>
    <p>
      Top days: <strong id="top_days"><code>{names(@top_days)}</code></strong>
    </p>
    <p>
      Events: <strong id="events"><code>{names(@events)}</code></strong>
    </p>
    <p>
      Local top days: <strong id="local_top_days"><code>{@local_top_days}</code></strong>
    </p>
    """
  end

  # Runs in the browser, over every event it holds - the undated ones included.
  def action(:read_top_days, _params, component) do
    top_days =
      top_days_query()
      |> DB.read()
      |> names()

    put_state(component, :local_top_days, top_days)
  end

  defp names(events), do: Enum.map_join(events, ",", & &1.name)

  defp top_days_query do
    Event
    |> sort(held_on: :desc)
    |> take(2)
  end
end
