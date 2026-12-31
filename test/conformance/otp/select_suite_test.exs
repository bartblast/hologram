defmodule Hologram.Conformance.OTP.SelectSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "select_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "select_SUITE"}, tmp_dir,
      failing: [
        {"deletes files (#3180) and opens them (#3184), which the client can't do yet, and starts " <>
           "the Dets server under a supervisor of the kernel app, which doesn't run on the client",
         [:select_test]}
      ]
    )
  end
end
