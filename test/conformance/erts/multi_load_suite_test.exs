defmodule Hologram.Conformance.ERTS.MultiLoadSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "multi_load_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "multi_load_SUITE"}, tmp_dir,
      failing: [
        {"compile code (#3298) and load it (#3297), which the client can't do yet",
         [:errors, :many, :on_load]}
      ]
    )
  end
end
