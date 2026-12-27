defmodule Hologram.Conformance.OTP.FormatSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "format_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "format_SUITE"}, tmp_dir, [])
  end
end
