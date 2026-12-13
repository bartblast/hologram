defmodule HologramFeatureTests.Components.OtherCalendar.Kiosks do
  use Hologram.Component
  use Hologram.DB

  alias HologramFeatureTests.Entities.Kiosk

  derived :kiosks, [Kiosk], &kiosks_query/0

  def template do
    ~HOLO"""
    <ul id="kiosks">
      {%for kiosk <- @kiosks}
        <li>{kiosk.name}</li>
      {/for}
    </ul>
    """
  end

  defp kiosks_query do
    sort(Kiosk, name)
  end
end
