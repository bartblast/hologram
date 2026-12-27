defmodule Hologram.Conformance.ERTS.RefSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "ref_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "ref_SUITE"}, tmp_dir,
      failing: [
        {"makes a process alias, which the client can't do yet (#2304)", [:internal_size]},
        {"spawns a process, which the client can't do yet (#2304)", [:wrap_1]},
        {"starts another node, which the client can't do", [:external_size]}
      ]
    )
  end
end
