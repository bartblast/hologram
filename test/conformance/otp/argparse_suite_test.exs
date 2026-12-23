defmodule Hologram.Conformance.OTP.ArgparseSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "argparse_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "argparse_SUITE"}, tmp_dir,
      failing: [
        {"expects an atom that doesn't exist to be refused, which the client doesn't do yet (#2571)",
         [:parser_error, :parser_error_usage, :type_validators]},
        {"expects the program to be named erl, and the client's is named hologram",
         [:usage_args_ordering, :usage_required_args]}
      ]
    )
  end
end
