defmodule Hologram.Conformance.OTP.ErlScanSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "erl_scan_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "erl_scan_SUITE"}, tmp_dir,
      failing: [
        {"measures the BEAM's memory with erts_debug:flat_size/1, which the client doesn't have, " <>
           "and past that expects names over 255 characters to be refused, which the client " <>
           "doesn't do yet (#2560)", [:otp_7810]}
      ]
    )
  end
end
