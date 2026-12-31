defmodule Hologram.Conformance.Elixir.Inspect.AlgebraTest do
  use Hologram.Test.StdlibCase, async: false

  test "inspect/algebra_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "inspect/algebra_test"}, tmp_dir, [])
  end
end
