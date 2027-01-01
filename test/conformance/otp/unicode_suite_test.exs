defmodule Hologram.Conformance.OTP.UnicodeSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  # A case that hangs runs again in a new browser, so it takes twice its case_timeout. Without room
  # for that, the test would time out before it can name the case.
  @tag timeout: 1_500_000
  test "unicode_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "unicode_SUITE"}, tmp_dir,
      # error_info calls the functions of unicode by a module name known only at run time.
      called: [:unicode],
      # random_lists and utf8_illegal_sequences_bif make hundreds of thousands of conversions or more,
      # which takes over 2 minutes, and longer on CI.
      case_timeout: 400_000,
      failing:
        from_otp(29, [
          {"open a file of the suite, which the client can't do yet (#3184), and past that need " <>
             "the file, which the page doesn't have", [:is_id, :is_whitespace]}
        ])
    )
  end
end
