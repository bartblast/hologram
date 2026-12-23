defmodule HologramFeatureTests.CompiledElixirFixture do
  def join_bits(sizes) do
    for size <- sizes, into: <<>>, do: <<size::size(size)>>
  end

  # The dot without parentheses reads a map's field, or calls the function when it's given a module.
  def read_awaited_sum(source) do
    {:read, source.awaited_sum}
  end

  def repeat_bytes(binary) do
    for <<byte <- binary>>, into: "", do: <<byte, byte>>
  end
end
