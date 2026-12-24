defmodule Hologram.Conformance.OTP.CalendarSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "calendar_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "calendar_SUITE"}, tmp_dir,
      failing: [
        {"runs an OS command, which the browser can't do", [:local_time_to_universal_time_dst]}
      ]
    )
  end
end
