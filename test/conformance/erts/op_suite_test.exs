defmodule Hologram.Conformance.ERTS.OpSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "op_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "op_SUITE"}, tmp_dir,
      # huge_bitstring_relop compares a bitstring of 512 MB, and bsl_bsr prints a large module on
      # OTP 28, which both take longer than the default limit.
      case_timeout: 50_000,
      failing:
        [
          {"compiles code at runtime, and the client doesn't have the compiler",
           [:bsl_bsr, :combined_relops, :logical, :t_not]},
          {"measures the BEAM's memory with erts_debug:flat_size/1, which the client doesn't have",
           [:range_tests]}
        ] ++
          from_otp(29, [
            {"compiles code at runtime, and the client doesn't have the compiler",
             [:complex_relop, :relop]}
          ]),
      not_run:
        before_otp(29, [
          {"takes longer than a case may run on OTP 28, and past that compiles code at runtime, and " <>
             "the client doesn't have the compiler", [:complex_relop, :relop]}
        ])
    )
  end
end
