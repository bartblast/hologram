defmodule Hologram.Conformance.ERTS.GuardSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "guard_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "guard_SUITE"}, tmp_dir,
      failing: [
        {"needs a port, and the client has none", [:type_tests]}
      ]
    )
  end
end
