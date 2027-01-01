defmodule HologramFeatureTests.LazyLoungesPage do
  use Hologram.Page
  use Hologram.DB

  alias Hologram.UI.Link
  alias HologramFeatureTests.Entities.Lounge
  alias HologramFeatureTests.LazyLoungePage

  route "/lazy-lounges"

  layout HologramFeatureTests.Components.DefaultLayout

  derived :lounges, [Lounge], fn -> sort(Lounge, name) end

  def template do
    ~HOLO"""
    <p>
      Lounges: <strong id="lounges"><code>{Enum.map_join(@lounges, ",", & &1.name)}</code></strong>
    </p>
    <div>
      {%for lounge <- @lounges}
        <Link to={LazyLoungePage, id: lounge.id}>Open {lounge.name}</Link>
      {/for}
    </div>
    """
  end
end
