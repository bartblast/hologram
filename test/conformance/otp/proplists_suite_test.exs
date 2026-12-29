defmodule Hologram.Conformance.OTP.ProplistsSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "proplists_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "proplists_SUITE"}, tmp_dir, [])
  end
end
