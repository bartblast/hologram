defmodule Hologram.Conformance.ERTS.BsUtfSuiteTest do
  use Hologram.Test.StdlibCase, async: false, ci_job: :bs_utf

  # A case that hangs runs again in a new browser, so it takes twice its case_timeout. Without room
  # for that, the test would time out before it can name the case. The limit stays under the
  # 60 minutes the CI step has.
  @tag timeout: 3_300_000
  test "bs_utf_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "bs_utf_SUITE"}, tmp_dir,
      # utf8_roundtrip goes through all 1.1 million code points, which takes over 10 minutes, and
      # longer on CI.
      case_timeout: 1_500_000,
      failing: [
        {"reads a file of the suite, which the page doesn't have", [:utf8_big_file]},
        {"wait for a message, which a case can't do until it runs in its own process (#2996)",
         [:utf16_roundtrip, :utf32_roundtrip, :utf8_illegal_sequences]}
      ]
    )
  end
end
