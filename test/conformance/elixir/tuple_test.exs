defmodule Hologram.Conformance.Elixir.TupleTest do
  use Hologram.Test.StdlibCase, async: false

  @failing [
    {"self/0 needs pausable execution, which is off",
     [:"test optional comma is supported in tuple literals"]}
  ]

  # The test file of Elixir 1.19 doesn't have this test.
  @failing_since_1_20 [
    {"self/0 needs pausable execution, which is off", [:"test evaluation order"]}
  ]

  test "tuple_test.exs", %{tmp_dir: tmp_dir} do
    since_1_20 =
      if Version.match?(System.version(), ">= 1.20.0"), do: @failing_since_1_20, else: []

    assert_suite_passes({:elixir, "tuple_test"}, tmp_dir, failing: @failing ++ since_1_20)
  end
end
