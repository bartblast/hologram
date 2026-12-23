defmodule Hologram.Conformance.OTP.Y2kSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "y2k_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "y2k_SUITE"}, tmp_dir, [])
  end
end
