defmodule Hologram.Conformance.ERTS.TimeSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  # A case that hangs runs again in a new browser, so it takes twice its case_timeout. Without room
  # for that, the test would time out before it can name the case.
  @tag timeout: 1_200_000
  test "time_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "time_SUITE"}, tmp_dir,
      # signed_time_unit_conversion can take over 30 s, and longer on CI.
      case_timeout: 150_000,
      failing: [
        {"starts another node, which the client can't do", [:local_to_univ_utc, :time_warp_modes]}
      ],
      not_run: [
        {"loops until a timer fires, which blocks the page, so the timer never fires until the " <>
           "client can preempt the loop (#2311)",
         [:erlang_timestamp, :monotonic_time_monotonicity, :time_unit_conversion]}
      ],
      own_process: true
    )
  end
end
