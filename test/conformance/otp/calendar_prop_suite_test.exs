defmodule Hologram.Conformance.OTP.CalendarPropSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "calendar_prop_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "calendar_prop_SUITE"}, tmp_dir,
      called: [:proper],
      case_timeout: 50_000,
      not_run:
        before_otp(29, [
          {"fails when the clock makes it draw an hour that repeats at the end of summer time, " <>
             "which OTP 29's version of the property allows", [:local_time_system_time_symmetry]}
        ]),
      own_process: true
    )
  end
end
