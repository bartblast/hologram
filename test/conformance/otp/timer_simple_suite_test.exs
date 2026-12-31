defmodule Hologram.Conformance.OTP.TimerSimpleSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "timer_simple_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "timer_simple_SUITE"}, tmp_dir,
      case_timeout: 60_000,
      own_process: true
    )
  end
end
