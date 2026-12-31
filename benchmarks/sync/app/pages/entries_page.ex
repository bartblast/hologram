defmodule HologramSyncBenchmark.EntriesPage do
  use Hologram.Page
  use Hologram.DB

  alias HologramSyncBenchmark.Entities.Entry

  route "/entries"

  layout HologramSyncBenchmark.Components.DefaultLayout

  # No client greets with this page: it holds the queries the read cost case times, so the build
  # gives each the index an app sorting that way would get.
  derived :by_created, [Entry], fn ->
    Entry
    |> sort(server_created_seq)
    |> take(50)
  end

  derived :by_position, [Entry], fn ->
    Entry
    |> sort(position)
    |> take(50)
  end

  derived :by_updated, [Entry], fn ->
    Entry
    |> sort(server_updated_seq)
    |> take(50)
  end

  def template do
    ~HOLO"""
    <p>{length(@by_position)}, {length(@by_created)}, {length(@by_updated)} entries</p>
    """
  end
end
