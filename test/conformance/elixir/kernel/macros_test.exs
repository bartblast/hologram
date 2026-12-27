defmodule Hologram.Conformance.Elixir.Kernel.MacrosTest do
  use Hologram.Test.StdlibCase, async: false

  test "kernel/macros_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/macros_test"}, tmp_dir, [])
  end
end
