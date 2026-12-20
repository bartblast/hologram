defmodule HologramPagesBenchmark.CatalogPage do
  use Hologram.Page
  use Hologram.DB

  alias HologramPagesBenchmark.Entities.Product

  route "/catalog"

  layout HologramPagesBenchmark.Components.Layout

  # A page of the products, which every action queries again in the browser, over the 10,000
  # products its replica holds: filtered by a category or not, sorted by one field and paged.
  @page_size 100

  # What the filter steps through: every product, then one category at a time.
  @filters [:all, :books, :garden, :music, :tools]

  # How many pages the paging steps through before it starts over.
  @page_count 6

  state :filter_index, :integer, default: 0
  state :page, :integer, default: 1
  state :sort, :atom, default: :name

  derived :category, :atom, fn filter_index -> Enum.at(@filters, filter_index) end

  derived :products, [Product], fn category, page, sort ->
    if category == :all do
      Product
      |> sort(^sort)
      |> paginate(page: ^page, size: ^@page_size)
    else
      Product
      |> filter(category == ^category)
      |> sort(^sort)
      |> paginate(page: ^page, size: ^@page_size)
    end
  end

  def template do
    ~HOLO"""
    <p>
      <button id="sort-name" $click={:sort_by, field: :name}>Sort by name</button>
      <button id="sort-price" $click={:sort_by, field: :price}>Sort by price</button>
      <button id="sort-stock" $click={:sort_by, field: :stock}>Sort by stock</button>
      <button id="next-filter" $click="next_filter">Next filter</button>
      <button id="next-page" $click="next_page">Next page</button>
      {@category}, page {@page}
    </p>
    <table>
      <tbody>
        {%for product <- @products}
          <tr>
            <td>{product.position}</td>
            <td>{product.name}</td>
            <td>{product.category}</td>
            <td>{product.price}</td>
            <td>{product.stock}</td>
          </tr>
        {/for}
      </tbody>
    </table>
    """
  end

  def action(:next_filter, _params, component) do
    filter_index = rem(component.state.filter_index + 1, length(@filters))

    put_state(component, filter_index: filter_index, page: 1)
  end

  def action(:next_page, _params, component) do
    page = rem(component.state.page, @page_count) + 1

    put_state(component, :page, page)
  end

  def action(:sort_by, %{field: field}, component) do
    put_state(component, sort: field, page: 1)
  end
end
