defmodule HologramPagesBenchmark.Bundles do
  use Hologram.DB

  alias HologramPagesBenchmark.Entities.Bundle
  alias HologramPagesBenchmark.Entities.Product

  # The bundles the bundles page lists, the same in every database, so every load does the same
  # work. Each one leads with a product and holds a few more.
  @count 300

  @products_per_bundle 4

  # Bundles per transaction. Each one's create and update open savepoints, so this keeps a
  # transaction under the 64 subtransactions past which Postgres slows down, as the products' do.
  @chunk_size 10

  @doc """
  Creates the bundles the database is missing, by position, and returns :ok. Runs on boot after
  the products are seeded, as server code with no user, so it writes past the access rules.
  """
  def seed! do
    existing =
      Bundle
      |> DB.read()
      |> MapSet.new(& &1.position)

    missing = Enum.reject(0..(@count - 1)//1, &MapSet.member?(existing, &1))

    if missing != [] do
      product_ids =
        Product
        |> sort(position)
        |> DB.read()
        |> Enum.map(& &1.id)
        |> List.to_tuple()

      missing
      |> Enum.chunk_every(@chunk_size)
      |> Enum.each(&create_chunk(&1, product_ids))
    end

    :ok
  end

  # Spread out by multiplying by primes, like the products, so the bundles hold products from
  # every category. A new entity records no links, so they're added by an update after the create.
  defp create(position, product_ids) do
    count = tuple_size(product_ids)

    bundle =
      [
        discount: rem(position * 7, 51),
        lead_id: elem(product_ids, rem(position * 37, count)),
        name: "Bundle #{rem(position * 211, 1_009)}",
        position: position
      ]
      |> Bundle.new()
      |> DB.create!()

    1..@products_per_bundle//1
    |> Enum.reduce(bundle, fn index, bundle ->
      add_relationship(
        bundle,
        :products,
        elem(product_ids, rem(position * 37 + index * 101, count))
      )
    end)
    |> DB.update!()
  end

  defp create_chunk(positions, product_ids) do
    {:ok, _created} =
      DB.transaction(fn -> {:ok, Enum.map(positions, &create(&1, product_ids))} end)
  end
end
