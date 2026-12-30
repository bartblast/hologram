defmodule Hologram.Conformance.Elixir.TupleTest do
  use Hologram.Test.StdlibCase, async: false

  test "tuple_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "tuple_test"}, tmp_dir, [])
  end
end
