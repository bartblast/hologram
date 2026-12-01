defmodule HologramFeatureTests.LazyTotalsPage do
  use Hologram.Page
  use Hologram.DB

  alias HologramFeatureTests.Entities.Shoe

  route "/lazy-totals/:initial_category"

  param :initial_category, :string

  layout HologramFeatureTests.Components.DefaultLayout

  state :category, :string

  derived :shoes, [Shoe], fn category ->
    Shoe
    |> filter(category == ^category)
    |> sort(name)
    |> take(3)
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
        Shown: <strong id="totals"><code>{length(@shoes)} of {@total}</code></strong>
      </p>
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
