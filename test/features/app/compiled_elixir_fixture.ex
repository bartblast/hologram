# The config lists this module in :bytecode_elixir_modules, so the browser runs what erlc made of it.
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

  # Calls a function it's given, so it runs on the scheduler when pausable execution is on.
  def rescue_argument_error(fun) do
    {:called, fun.()}
  rescue
    error in ArgumentError -> {:rescued, error}
  end
end
