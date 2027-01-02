defmodule Hologram.Conformance.OTP.ListsSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "lists_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "lists_SUITE"}, tmp_dir,
      # subtract works on lists of 262,144 items, which takes longer than the default limit.
      case_timeout: 50_000,
      failing: [
        {"asks the BEAM for the list of its C functions, which the client doesn't have",
         [:error_info]}
      ],
      not_run: [
        {"passes without checking anything, since the docs to test are in the module's BEAM file, which " <>
           "the browser doesn't have, and the suite ignores the error for that", [:doctests]}
      ]
    )
  end
end
