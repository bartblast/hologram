defmodule HologramFeatureTests.Components.LazySearch.CheapShoes do
  use Hologram.Component
  use Hologram.DB

  alias HologramFeatureTests.Entities.Shoe

  prop :shoes, [Shoe]

  derived :cheap_shoes, [Shoe], fn shoes -> Enum.filter(shoes, &(&1.price < 50)) end

  def template do
    ~HOLO"""
    <p>
      Cheap: <strong id="cheap_shoes"><code>{Enum.map_join(@cheap_shoes, ",", & &1.name)}</code></strong>
    </p>
    {%if ready?(:cheap_shoes) and @cheap_shoes == []}
      <p id="no_cheap_shoes">No cheap shoes</p>
    {/if}
    """
  end
end
