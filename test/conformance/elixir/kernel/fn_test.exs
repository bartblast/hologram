defmodule Hologram.Conformance.Elixir.Kernel.FnTest do
  use Hologram.Test.StdlibCase, async: false

  test "kernel/fn_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/fn_test"}, tmp_dir, [])
  end
end
