defmodule Hologram.Conformance.Elixir.Kernel.CharlistTest do
  use Hologram.Test.StdlibCase, async: false

  test "kernel/charlist_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/charlist_test"}, tmp_dir, [])
  end
end
