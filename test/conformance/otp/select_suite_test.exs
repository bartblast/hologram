defmodule Hologram.Conformance.OTP.SelectSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "select_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "select_SUITE"}, tmp_dir,
      failing: [
        {"deletes files and keeps Dets tables in them, which the client can't do yet (#1532)",
         [:select_test]}
      ]
    )
  end
end
