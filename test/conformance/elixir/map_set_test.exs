defmodule Hologram.Conformance.Elixir.MapSetTest do
  use Hologram.Test.StdlibCase, async: false

  test "map_set_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "map_set_test"}, tmp_dir, [])
  end
end
