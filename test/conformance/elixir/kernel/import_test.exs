defmodule Hologram.Conformance.Elixir.Kernel.ImportTest do
  use Hologram.Test.StdlibCase, async: false

  test "kernel/import_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/import_test"}, tmp_dir, [])
  end
end
