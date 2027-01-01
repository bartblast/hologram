defmodule Hologram.Conformance.OTP.UnicodeUtilSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "unicode_util_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "unicode_util_SUITE"}, tmp_dir,
      failing: [
        {"reads a file of the suite, which the client can't do yet (#1532)",
         [:gc, :lookup, :nfc, :nfd, :nfkc, :nfkd]}
      ],
      not_run: [
        {"reads a file in another process, which the client can't do yet (#1532), and waits " <>
           "2 minutes for its answer", [:count]}
      ]
    )
  end
end
