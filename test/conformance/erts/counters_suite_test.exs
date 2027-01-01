defmodule Hologram.Conformance.ERTS.CountersSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "counters_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "counters_SUITE"}, tmp_dir, [])
  end
end
