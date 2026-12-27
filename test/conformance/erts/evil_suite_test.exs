defmodule Hologram.Conformance.ERTS.EvilSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "evil_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "evil_SUITE"}, tmp_dir,
      failing: [
        {"spawns a process, which the client can't do yet (#2304)", [:heap_frag]}
      ]
    )
  end
end
