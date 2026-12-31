defmodule Hologram.Conformance.OTP.TimerSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "timer_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "timer_SUITE"}, tmp_dir,
      # do_big_test, the only case, waits for random timeouts for over a minute.
      case_timeout: 120_000,
      own_process: true
    )
  end
end
