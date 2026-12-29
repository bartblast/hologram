defmodule Hologram.Conformance.ERTS.BsUtfSuiteTest do
  use Hologram.Test.StdlibCase, async: false, ci_job: :bs_utf

  # A case that hangs runs again in a new browser, so it takes twice its case_timeout. Without room
  # for that, the test would time out before it can name the case. The limit stays under the
  # 60 minutes the CI step has.
  @tag timeout: 3_300_000
  test "bs_utf_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "bs_utf_SUITE"}, tmp_dir,
      # utf16_illegal_sequences takes over half the default limit, so it can take longer than that
      # on a slow machine.
      case_timeout: 50_000,
      failing: [
        {"reads a file, which the client can't do yet (#1532)", [:utf8_big_file]},
        {"wait for a message, which a case can't do until it runs in its own process (#2996)",
         [:utf16_roundtrip, :utf32_roundtrip, :utf8_illegal_sequences]}
      ],
      not_run: [
        {"goes through all 1.1 million code points, which takes longer than a case may run",
         [:utf8_roundtrip]}
      ]
    )
  end
end
