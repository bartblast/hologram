defmodule Hologram.Conformance.ERTS.CountersSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "counters_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "counters_SUITE"}, tmp_dir,
      failing: [
        {"lists the functions a module exports, which the client can't do yet (#2973)",
         [:error_info]},
        {"wait for a message, which a case can't do until it runs in its own process (#2996)",
         [:indep, :write_concurrency]}
      ]
    )
  end
end
