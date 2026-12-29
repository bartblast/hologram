defmodule Hologram.Conformance.Elixir.TupleTest do
  use Hologram.Test.StdlibCase, async: false

  @failing [
    {"evaluates code, which the client can't do yet (#2330)",
     [:"test optional comma is supported in tuple literals"]}
  ]

  test "tuple_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "tuple_test"}, tmp_dir, failing: @failing)
  end
end
