defmodule Hologram.Conformance.OTP.ArgparseSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "argparse_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "argparse_SUITE"}, tmp_dir,
      failing: [
        {"expects the atom K to exist, which the BEAM makes when it scans Erlang source, " <>
           "and which nothing on the client names", [:invalid_arguments]},
        {"expects the program to be named erl, and the client's is named hologram",
         [:usage_args_ordering, :usage_required_args]}
      ]
    )
  end
end
