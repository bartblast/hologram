defmodule Hologram.Conformance.OTP.ErlInternalSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "erl_internal_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "erl_internal_SUITE"}, tmp_dir,
      # behav calls behaviour_info/1 of each of these modules by a name known only at run time.
      called: [
        :application,
        :gen_event,
        :gen_fsm,
        :gen_server,
        :gen_statem,
        :supervisor,
        :supervisor_bridge
      ]
    )
  end
end
