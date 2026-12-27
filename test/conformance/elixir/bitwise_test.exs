defmodule Hologram.Conformance.Elixir.BitwiseTest do
  use Hologram.Test.StdlibCase, async: false

  test "bitwise_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "bitwise_test"}, tmp_dir, [])
  end
end
