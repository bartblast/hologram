defmodule Hologram.Conformance.ERTS.GuardSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "guard_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "guard_SUITE"}, tmp_dir,
      failing: [
        {"expects its process not to be <0.0.0>, which is the client's page process",
         [:guard_bifs]},
        {"needs a port, and the client has none", [:type_tests]},
        {"spawns a process, which the client can't do yet (#2304)",
         [:guard_bif_binary_part, :test_heap_guards]}
      ]
    )
  end
end
