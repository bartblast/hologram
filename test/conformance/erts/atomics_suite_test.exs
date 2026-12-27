defmodule Hologram.Conformance.ERTS.AtomicsSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "atomics_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "atomics_SUITE"}, tmp_dir,
      failing: [
        {"lists the functions a module exports, which the client can't do yet (#2973)",
         [:error_info]}
      ]
    )
  end
end
