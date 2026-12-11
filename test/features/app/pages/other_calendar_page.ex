defmodule HologramFeatureTests.OtherCalendarPage do
  use Hologram.Page
  use Hologram.DB

  alias HologramFeatureTests.Components.OtherCalendar.Kiosks
  alias HologramFeatureTests.Entities.Kiosk

  route "/other-calendar"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :string

  def init(_params, component, _server) do
    put_state(component, :result, "none")
  end

  # No label may be a substring of another, since the browser driver matches a button by substring.
  def template do
    ~HOLO"""
    <p>
      <button $click="ask_malformed_date"> Ask about a malformed date </button>
      <button $click="ask_other_date"> Ask about a well-formed date </button>
      <button $click="ask_other_time"> Ask about a well-formed time </button>
    </p>
    <Kiosks cid="kiosks" />
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    """
  end

  # Each question runs in the browser, about a value in a calendar other than Calendar.ISO, which
  # the server refuses too, so the rule reads the stored nil. The server refuses the malformed date
  # and the time without asking their calendar, and asks it about the well-formed date, then
  # refuses that since no date column holds it.
  def action(:ask_malformed_date, _params, component) do
    ask(component, "malformed_date",
      due: %Date{calendar: HologramFeatureTests.OtherCalendar, year: 2026, month: 6.5, day: 1}
    )
  end

  def action(:ask_other_date, _params, component) do
    ask(component, "other_date",
      due: %Date{calendar: HologramFeatureTests.OtherCalendar, year: 2026, month: 6, day: 1}
    )
  end

  def action(:ask_other_time, _params, component) do
    ask(component, "other_time",
      opens_at: %Time{
        calendar: HologramFeatureTests.OtherCalendar,
        hour: 9,
        minute: 0,
        second: 0,
        microsecond: {0, 0}
      }
    )
  end

  defp ask(component, name, change) do
    allowed = can?(nil, :update, kiosk(), change)

    put_state(component, :result, "#{name}_#{allowed}")
  end

  defp kiosk do
    Kiosk
    |> filter(name: "the kiosk")
    |> one()
    |> DB.read()
  end
end
