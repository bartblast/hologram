defmodule Hologram.Conformance.OTP.UnicodeUtilSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "unicode_util_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "unicode_util_SUITE"}, tmp_dir,
      failing: [
        {"read a file of the suite, which the page doesn't have",
         [:gc, :lookup, :nfc, :nfd, :nfkc, :nfkd]}
      ],
      not_run: [
        {"reads a file of the suite, which the page doesn't have, in another process, and waits " <>
           "2 minutes for its answer", [:count]}
      ]
    )
  end
end
