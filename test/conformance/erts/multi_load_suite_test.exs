defmodule Hologram.Conformance.ERTS.MultiLoadSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "multi_load_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "multi_load_SUITE"}, tmp_dir,
      failing: [
        {"compile code and load it, which the client can't do yet (#2330)",
         [:errors, :many, :on_load]}
      ]
    )
  end
end
