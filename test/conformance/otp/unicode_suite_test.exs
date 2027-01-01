defmodule Hologram.Conformance.OTP.UnicodeSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  # A case that hangs runs again in a new browser, so it takes twice its case_timeout. Without room
  # for that, the test would time out before it can name the case.
  @tag timeout: 1_200_000
  test "unicode_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "unicode_SUITE"}, tmp_dir,
      # error_info calls the functions of unicode by a module name known only at run time.
      called: [:unicode],
      # random_lists and utf8_illegal_sequences_bif make hundreds of thousands of conversions or more,
      # which takes over a minute, and longer on CI. The limit leaves plenty of room, since
      # utf8_illegal_sequences_bif is listed as failing, and one that times out fails the suite.
      case_timeout: 240_000,
      failing:
        [
          {"wait for a message, which a case can't do until it runs in its own process (#2996)",
           [:roundtrips, :utf8_illegal_sequences_bif]}
        ] ++
          from_otp(29, [
            {"open a file of the suite, which the client can't do yet (#3184), and past that need " <>
               "the file, which the page doesn't have", [:is_id, :is_whitespace]}
          ])
    )
  end
end
