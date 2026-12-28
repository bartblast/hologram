defmodule Hologram.Conformance.OTP.UnicodeSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "unicode_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "unicode_SUITE"}, tmp_dir,
      # ex_binaries_errors_utf32_big and ex_binaries_errors_utf32_little convert several binaries of
      # about 5 to 20 KB, each once for every character in it, which can take longer than the default
      # limit.
      case_timeout: 50_000,
      failing:
        [
          {"asks for the functions the module exports with module_info/1, which the client doesn't have",
           [:error_info]},
          {"waits for a message, which a case can't do until it runs in its own process (#2996)",
           [:roundtrips]}
        ] ++
          from_otp(29, [
            {"reads a file of the suite, which the client can't do yet (#1532)",
             [:is_id, :is_whitespace]}
          ]),
      not_run: [
        {"makes hundreds of thousands of conversions or more, which takes longer than a case may run",
         [:random_lists, :utf16_illegal_sequences_bif, :utf8_illegal_sequences_bif]}
      ]
    )
  end
end
