defmodule Hologram.Conformance.OTP.QueueSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "queue_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "queue_SUITE"}, tmp_dir, called: [:queue])
  end
end
