defmodule HologramPagesBenchmark.FeaturedPage do
  use Hologram.Page
  use Hologram.DB

  alias HologramPagesBenchmark.Entities.Product

  route "/featured"

  layout HologramPagesBenchmark.Components.Layout

  # An action that writes one product in the browser, which four live queries on the page read:
  # each one runs again over the replica's 10,000 products before the render.
  @list_size 20

  # The category whose products the page lists, with the featured ones marked. One that some of
  # the seeded featured products are in.
  @category :music

  # Each pair of writes features a product and then takes it back, so a load that writes an even
  # number of times leaves the database as it found it, and every load does the same work.
  state :writes, :integer, default: 0

  derived :category, :atom, fn -> @category end

  derived :category_products, [Product], fn ->
    Product
    |> filter(category == ^@category)
    |> sort(price)
    |> take(^@list_size)
  end

  derived :featured, [Product], fn ->
    Product
    |> filter(featured == true)
    |> sort(name)
    |> take(^@list_size)
  end

  derived :featured_count, :integer, fn ->
    Product
    |> filter(featured == true)
    |> count()
  end

  derived :featured_in_category, :integer, fn ->
    Product
    |> filter(category == ^@category and featured == true)
    |> count()
  end

  def template do
    ~HOLO"""
    <p>
      <button id="toggle-featured" $click="toggle_featured">Feature a product</button>
      {@featured_count} featured, {@featured_in_category} of them in {@category}
    </p>
    <table>
      <tbody>
        {%for product <- @category_products}
          <tr class={if product.featured do "highlighted" else nil end}>
            <td>{product.name}</td>
            <td>{product.price}</td>
          </tr>
        {/for}
      </tbody>
    </table>
    <ul>
      {%for product <- @featured}
        <li>{product.name}</li>
      {/for}
    </ul>
    """
  end

  # The two writes of a pair go to the same product, a different one for each pair.
  def action(:toggle_featured, _params, component) do
    writes = component.state.writes
    product = Enum.at(component.derived.category_products, rem(div(writes, 2) * 7, @list_size))

    {:ok, _product} = DB.update(Product, product.id, featured: !product.featured)

    put_state(component, :writes, writes + 1)
  end
end
