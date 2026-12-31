defmodule Hologram.Conformance.OTP.SupervisorBridgeSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "supervisor_bridge_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "supervisor_bridge_SUITE"}, tmp_dir,
      called: [:supervisor_bridge_SUITE],
      case_timeout: 15_000,
      failing: [
        {"registers a global name, and the client doesn't have the global name server (#3220)",
         [:simple_global_supervisor]}
      ],
      own_process: true
    )
  end
end
