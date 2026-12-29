defmodule Hologram.Conformance.ERTS.BsBincompSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "bs_bincomp_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "bs_bincomp_SUITE"}, tmp_dir,
      failing: [
        {"traces calls, which the client can't do yet (#2329)", [:tracing]}
      ]
    )
  end
end
