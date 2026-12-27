defmodule Hologram.Conformance.ERTS.BsBincompSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "bs_bincomp_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "bs_bincomp_SUITE"}, tmp_dir,
      failing: [
        {"spawns a process, which the client can't do yet (#2304), and traces calls, " <>
           "which it can't do yet either (#2329)", [:tracing]}
      ]
    )
  end
end
