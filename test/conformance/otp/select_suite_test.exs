defmodule Hologram.Conformance.OTP.SelectSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "select_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "select_SUITE"}, tmp_dir,
      failing: [
        {"opens a file, which the client can't do yet (#3184), and past that starts the Dets server " <>
           "under a supervisor of the kernel app, which doesn't run on the client",
         [:select_test]}
      ],
      own_process: true
    )
  end
end
