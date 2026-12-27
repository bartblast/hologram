defmodule Hologram.Conformance.Elixir.FunctionTest do
  use Hologram.Test.StdlibCase, async: false

  test "function_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "function_test"}, tmp_dir, [])
  end
end
