defmodule Hologram.Conformance.OTP.UnicodeUtilSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "unicode_util_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "unicode_util_SUITE"}, tmp_dir,
      failing: [
        {"reads a file of the suite, which the client can't do yet (#1532)",
         [:gc, :lookup, :nfc, :nfd, :nfkc, :nfkd]},
        {"receives a message, which the client can't do yet (#2304), and past that reads a file, " <>
           "which the client can't do yet either (#1532)", [:count]}
      ]
    )
  end
end
