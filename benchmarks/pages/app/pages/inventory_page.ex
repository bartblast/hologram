defmodule HologramPagesBenchmark.InventoryPage do
  use Hologram.Page
  use Hologram.DB

  alias HologramPagesBenchmark.Entities.Product

  route "/inventory"

  layout HologramPagesBenchmark.Components.Layout

  # A page that is all loading: its scenario times how long the browser takes to hold every
  # entity, the products and the bundles, first filled from the server into an empty replica, then
  # after a reload read back from IndexedDB and caught up. Its live queries run again over the
  # 10,000 products each time the replica changes, so the page shows what a load costs on a page
  # that reads them.
  @list_size 200

  # Products with less stock than this count as low.
  @low_stock 3

  derived :low_stock, [Product], fn ->
    Product
    |> filter(stock < ^@low_stock)
    |> sort(name)
    |> take(^@list_size)
  end

  derived :low_stock_count, :integer, fn ->
    Product
    |> filter(stock < ^@low_stock)
    |> count()
  end

  derived :out_of_stock_count, :integer, fn ->
    Product
    |> filter(stock == 0)
    |> count()
  end

  derived :product_count, :integer, fn -> count(Product) end

  def template do
    ~HOLO"""
    <p>
      {@product_count} products, {@low_stock_count} low in stock, {@out_of_stock_count} out of stock
    </p>
    <table>
      <tbody>
        {%for product <- @low_stock}
          <tr>
            <td>{product.name}</td>
            <td>{product.category}</td>
            <td>{product.stock}</td>
          </tr>
        {/for}
      </tbody>
    </table>
    """
  end
end
