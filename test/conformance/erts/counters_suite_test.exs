defmodule Hologram.Conformance.ERTS.CountersSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "counters_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "counters_SUITE"}, tmp_dir,
      failing: [
        {"lists the functions a module exports, which the client can't do yet (#2973)",
         [:error_info]},
        {"spawns processes, which the client can't do yet (#2304)", [:indep, :write_concurrency]}
      ]
    )
  end
end
