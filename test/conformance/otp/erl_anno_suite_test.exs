defmodule Hologram.Conformance.OTP.ErlAnnoSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "erl_anno_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "erl_anno_SUITE"}, tmp_dir, [])
  end
end
