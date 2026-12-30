defmodule Hologram.Conformance.ERTS.TimerBifSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "timer_bif_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "timer_bif_SUITE"}, tmp_dir,
      case_timeout: 50_000,
      failing: [
        {"starts another node, which the client can't do",
         [:evil_timers, :send_after_e, :start_timer_e]}
      ],
      not_run: [
        {"waits for a message that only the BEAM sends, when asked with " <>
           "erts_debug:set_internal_state/2", [:multizero_timeout_in_timeout]}
      ],
      own_process: true
    )
  end
end
