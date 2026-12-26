defmodule Hologram.Conformance.OTP.ErlScanSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "erl_scan_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "erl_scan_SUITE"}, tmp_dir, [])
  end
end
