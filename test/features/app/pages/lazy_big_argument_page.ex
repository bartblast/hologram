defmodule HologramFeatureTests.LazyBigArgumentPage do
  use Hologram.Page
  use Hologram.DB

  alias HologramFeatureTests.Entities.Shoe

  route "/lazy-big-argument"

  layout HologramFeatureTests.Components.DefaultLayout

  state :excluded_category, :string, default: "running"

  derived :shoes, [Shoe], fn excluded_category ->
    Shoe
    |> filter(category != ^excluded_category)
    |> sort(name)
  end

  def template do
    ~HOLO"""
    <p>
      <button $click="exclude_big_category">Exclude big category</button>
    </p>
    <p>
      Shoes: <strong id="shoes"><code>{Enum.map_join(@shoes, ",", & &1.name)}</code></strong>
    </p>
    {%if not ready?(:shoes)}
      <p id="loading">Loading</p>
    {/if}
    """
  end

  # A sync request carries the category twice, in the query's arguments and in the key made of its
  # filter, and JSON spells a line break in 2 characters. So the request takes 1,200,000 bytes of
  # JSON, and 600,000 in the server's own format, which it takes up to 1,000,000 of.
  def action(:exclude_big_category, _params, component) do
    put_state(component, :excluded_category, String.duplicate("\n", 300_000))
  end
end
