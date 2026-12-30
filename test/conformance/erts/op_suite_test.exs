defmodule Hologram.Conformance.ERTS.OpSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "op_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "op_SUITE"}, tmp_dir,
      failing: [
        {"compiles code at runtime, and the client doesn't have the compiler",
         [:bsl_bsr, :combined_relops, :complex_relop, :logical, :relop, :t_not]}
      ]
    )
  end
end
