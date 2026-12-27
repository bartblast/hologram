defmodule Hologram.Conformance.Elixir.IntegerTest do
  use Hologram.Test.StdlibCase, async: false

  test "integer_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "integer_test"}, tmp_dir, [])
  end
end
