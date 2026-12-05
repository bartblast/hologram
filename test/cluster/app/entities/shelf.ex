defmodule HologramClusterTests.Entities.Shelf do
  use Hologram.Entity, sync_mode: :lazy

  alias HologramClusterTests.Entities.Book

  attribute :name, :string

  relationship :books, [Book], inverse: shelf

  # Which book it holds depends on the order of the statuses.
  derived :next_books, [Book], fn books ->
    books
    |> sort(status)
    |> take(1)
  end

  # Which books it holds doesn't depend on the order of the statuses.
  derived :open_books, [Book], fn books -> filter(books, status == :open) end

  # World-readable, so a synced client is sent the rows its queries read.
  allow :read
end
