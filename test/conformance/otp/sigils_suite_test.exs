defmodule Hologram.Conformance.OTP.SigilsSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "sigils_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "sigils_SUITE"}, tmp_dir, [])
  end
end
