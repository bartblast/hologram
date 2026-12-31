defmodule Hologram.Conformance.OTP.ListsSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "lists_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "lists_SUITE"}, tmp_dir,
      # subtract works on lists of 262,144 items, which takes longer than the default limit.
      case_timeout: 50_000,
      failing: [
        {"asks the BEAM for the list of its C functions, which the client doesn't have",
         [:error_info]},
        {"opens the module's BEAM file to read its docs, which the client can't do yet (#3184), " <>
           "and past that needs the file, which the browser doesn't have", [:doctests]}
      ]
    )
  end
end
