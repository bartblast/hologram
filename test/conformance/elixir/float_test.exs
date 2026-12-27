defmodule Hologram.Conformance.Elixir.FloatTest do
  use Hologram.Test.StdlibCase, async: false

  test "float_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "float_test"}, tmp_dir, [])
  end
end
