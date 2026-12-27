# Client code only names these functions in the arguments of other calls, like :timer.tc/3, one call
# for each function. A direct call or a capture of one would put it in the bundle anyway.
defmodule HologramFeatureTests.NamedCallsFixture do
  def captured(number), do: {:captured, number}

  def timed_from_elixir(a, b), do: {:timed_from_elixir, a + b}

  def timed_from_erlang(a, b), do: {:timed_from_erlang, a + b}
end
