defmodule Hologram.Conformance.Elixir.RangeTest do
  use Hologram.Test.StdlibCase, async: false

  test "range_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "range_test"}, tmp_dir, [])
  end
end
