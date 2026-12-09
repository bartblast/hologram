defmodule HologramFeatureTests.LazyLoadMorePage do
  use Hologram.Page
  use Hologram.DB

  alias Hologram.UI.Link
  alias HologramFeatureTests.Entities.Shoe
  alias HologramFeatureTests.LazyShoePage

  route "/lazy-load-more"

  layout HologramFeatureTests.Components.DefaultLayout

  state :page_size, :integer

  derived :shoes, [Shoe], fn page_size ->
    Shoe
    |> sort(name)
    |> take(^page_size)
  end

  def init(_params, component, _server) do
    put_state(component, :page_size, 5)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="load_more">Load more</button>
    </p>
    <div>
      {%for shoe <- @shoes}
        <Link to={LazyShoePage, id: shoe.id}>Open {shoe.name}</Link>
      {/for}
    </div>
    <div id="list">
      <p>
        Shoes: <strong id="shoes"><code>{Enum.map_join(@shoes, ",", & &1.name)}</code></strong>
      </p>
      {%if not ready?(:shoes)}
        <p id="loading">Loading</p>
      {/if}
    </div>
    """
  end

  def action(:load_more, _params, component) do
    put_state(component, :page_size, component.state.page_size + 5)
  end
end
