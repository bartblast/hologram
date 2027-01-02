defmodule Hologram.Conformance.Elixir.ProcessTest do
  use Hologram.Test.StdlibCase, async: false

  test "process_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "process_test"}, tmp_dir, [])
  end
end
