defmodule HologramPagesBenchmark.RawCalls do
  # What the raw speed page calls in another module. The functions do next to nothing, so the time
  # goes to the calls. They're in a module of their own because bytecode compiles a call inside
  # a module to something else.
  def add(n, acc), do: acc + n

  def wrap(acc) when acc > 1_000, do: 0
  def wrap(acc), do: acc
end
