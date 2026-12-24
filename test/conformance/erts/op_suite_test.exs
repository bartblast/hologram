defmodule Hologram.Conformance.ERTS.OpSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "op_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "op_SUITE"}, tmp_dir,
      failing: [
        {"compiles code at runtime, and the client doesn't have the compiler",
         [:bsl_bsr, :combined_relops, :complex_relop, :logical, :relop, :t_not]},
        {"measures the BEAM's memory with erts_debug:flat_size/1, which the client doesn't have",
         [:range_tests]}
      ],
      not_run:
        from_otp(29, [
          {"compares a bitstring of 512 MB, which can crash the browser's tab",
           [:huge_bitstring_relop]}
        ])
    )
  end
end
