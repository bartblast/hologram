defmodule Hologram.Conformance.OTP.SupervisorBridgeSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "supervisor_bridge_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "supervisor_bridge_SUITE"}, tmp_dir,
      called: [:supervisor_bridge_SUITE],
      case_timeout: 15_000,
      own_process: true
    )
  end
end
