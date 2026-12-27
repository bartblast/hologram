defmodule Hologram.Conformance.Elixir.Kernel.WithTest do
  use Hologram.Test.StdlibCase, async: false

  test "kernel/with_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/with_test"}, tmp_dir, [])
  end
end
