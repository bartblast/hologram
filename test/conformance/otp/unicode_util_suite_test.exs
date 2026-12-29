defmodule Hologram.Conformance.OTP.UnicodeUtilSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "unicode_util_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "unicode_util_SUITE"}, tmp_dir,
      failing: [
        {"reads a file of the suite, which the client can't do yet (#1532)",
         [:gc, :lookup, :nfc, :nfd, :nfkc, :nfkd]},
        {"waits for a message, which a case can't do until it runs in its own process " <>
           "(#2996), and past that reads a file, which the client can't do yet (#1532)", [:count]}
      ]
    )
  end
end
