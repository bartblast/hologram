defmodule HologramFeatureTests.LazyFilterPage do
  use Hologram.Page
  use Hologram.DB

  alias HologramFeatureTests.Entities.Shoe

  route "/lazy-filter/:initial_category"

  param :initial_category, :string

  layout HologramFeatureTests.Components.DefaultLayout

  state :category, :string

  derived :shoes, [Shoe], fn category ->
    Shoe
    |> filter(category == ^category)
    |> sort(name)
  end

  derived :total, :integer, fn category ->
    Shoe
    |> filter(category == ^category)
    |> count()
  end

  def init(params, component, _server) do
    put_state(component, :category, params.initial_category)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click={:show, category: "climbing"}>Show climbing</button>
      <button $click={:show, category: "hiking"}>Show hiking</button>
      <button $click={:show, category: "running"}>Show running</button>
    </p>
    <div id="list">
      <p>
        Category: <strong id="category"><code>{@category}</code></strong>
      </p>
      <p>
        Shoes: <strong id="shoes"><code>{Enum.map_join(@shoes, ",", & &1.name)}</code></strong>
      </p>
      <p>
        Total: <strong id="total"><code>{@total}</code></strong>
      </p>
      {%if not ready?(:shoes)}
        <p id="loading">Loading</p>
      {/if}
      {%if not ready?(:total)}
        <p id="counting">Counting</p>
      {/if}
    </div>
    """
  end

  def action(:show, params, component) do
    put_state(component, :category, params.category)
  end
end
