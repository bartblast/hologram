defmodule Hologram.Conformance.OTP.UnicodeUtilSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "unicode_util_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "unicode_util_SUITE"}, tmp_dir,
      failing: [
        {"read a file of the suite, which the page doesn't have",
         [:gc, :lookup, :nfc, :nfd, :nfkc, :nfkd]},
        {"waits for a message, which a case can't do until it runs in its own process " <>
           "(#2996), and past that reads a file of the suite, which the page doesn't have",
         [:count]}
      ]
    )
  end
end
