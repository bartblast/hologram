defmodule HologramClusterTests.Components.LentShelves do
  use Hologram.Component
  use Hologram.DB

  alias HologramClusterTests.Entities.Shelf

  # Queries of a lazy type, each through a derived field of the entity.
  derived :next_lent, [Shelf], &next_lent_query/0
  derived :open_lent, [Shelf], &open_lent_query/0

  def template do
    ~HOLO"""
    <p>Next book lent: <strong id="next_lent">{Enum.map_join(@next_lent, ",", & &1.name)}</strong></p>
    <p>Open book lent: <strong id="open_lent">{Enum.map_join(@open_lent, ",", & &1.name)}</strong></p>
    """
  end

  defp next_lent_query do
    filter(Shelf, any(book <- next_books, book.lent == true))
  end

  defp open_lent_query do
    filter(Shelf, any(book <- open_books, book.lent == true))
  end
end
