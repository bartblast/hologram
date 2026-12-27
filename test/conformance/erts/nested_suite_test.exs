defmodule Hologram.Conformance.ERTS.NestedSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "nested_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "nested_SUITE"}, tmp_dir,
      failing: [
        {"receives a message, which the client can't do yet (#2304)", [:case_in_after]},
        {"registers a process, which the client can't do yet (#2304)", [:bif_in_bif]}
      ]
    )
  end
end
