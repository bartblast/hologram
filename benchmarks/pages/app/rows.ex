defmodule HologramPagesBenchmark.Rows do
  # The rows the list pages show, the same on every load, so every load does the same work. The
  # values and labels are spread out by multiplying by primes, so sorting them moves most rows.
  def build(count) do
    Enum.map(1..count//1, &build_row/1)
  end

  def build_row(id) do
    %{id: id, label: "item-#{rem(id * 7_919, 10_007)}", value: rem(id * 104_729, 1_000)}
  end

  # Changes the row at the given position, so a page can change a different row each time.
  def change(rows, index) do
    List.update_at(rows, rem(index, length(rows)), fn row ->
      value = rem(row.value + 1, 1_000)
      %{row | label: "item-#{rem(row.id * 7_919 + value, 10_007)}", value: value}
    end)
  end
end
