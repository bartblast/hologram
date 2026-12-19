defmodule HologramPagesBenchmark.Products do
  use Hologram.DB

  alias HologramPagesBenchmark.Entities.Product

  # The products the data layer pages query, the same in every database, so every load does the
  # same work. A load's browser holds all of them once its replica is filled.
  @count 10_000

  @categories [:books, :games, :garden, :kitchen, :music, :outdoor, :tools, :toys]

  # Rows per transaction, under the 64 subtransactions past which Postgres slows down, since each
  # create opens savepoints (see the sync benchmark's seeding).
  @chunk_size 30

  @max_concurrency 8

  def categories, do: @categories

  @doc """
  Creates the products the database is missing, by position, and returns :ok. Runs on boot, as
  server code with no user, so it writes past the access rules.
  """
  def seed! do
    stored =
      Product
      |> count()
      |> DB.read()

    if stored < @count do
      existing =
        Product
        |> DB.read()
        |> MapSet.new(& &1.position)

      0..(@count - 1)//1
      |> Stream.reject(&MapSet.member?(existing, &1))
      |> Stream.map(&build/1)
      |> Stream.chunk_every(@chunk_size)
      |> Task.async_stream(&create_chunk/1,
        max_concurrency: @max_concurrency,
        timeout: :infinity
      )
      |> Enum.each(fn
        {:ok, _created} -> :ok
        # A failed chunk only shows up here when the caller traps exits, as a supervisor does.
        {:exit, reason} -> raise "creating products failed: #{Exception.format_exit(reason)}"
      end)
    end

    :ok
  end

  # Spread out by multiplying by primes, so sorting by any field moves most products, and every
  # category gets its share. One in 100 starts featured.
  defp build(position) do
    Product.new(
      category: Enum.at(@categories, rem(position * 31, length(@categories))),
      featured: rem(position, 100) == 0,
      name: "product-#{rem(position * 7_919, 10_007)}",
      position: position,
      price: rem(position * 104_729, 10_000),
      stock: rem(position * 13, 50)
    )
  end

  defp create_chunk(products) do
    {:ok, _created} = DB.transaction(fn -> {:ok, Enum.map(products, &DB.create!/1)} end)
  end
end
