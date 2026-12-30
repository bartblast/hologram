defmodule Hologram.Conformance.ERTS.StatisticsSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "statistics_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "statistics_SUITE"}, tmp_dir,
      failing: [
        {"asks for the BEAM's statistics, which the client doesn't have yet (#2312)",
         [
           :badarg,
           :garbage_collection,
           :io,
           :msacc,
           :reductions,
           :reductions_big,
           :run_queues_lengths_active_tasks,
           :wall_clock_sanity,
           :wall_clock_update,
           :wall_clock_zero_diff
         ]},
        {"asks for system info that the client doesn't have yet (#3199)",
         [:runtime_sanity, :scheduler_wall_time, :scheduler_wall_time_all]},
        {"blocks all but one of the BEAM's schedulers with system_flag/2, which the " <>
           "client doesn't have yet (#3199)", [:run_queue_one]},
        {"turns on the BEAM's scheduler wall time with system_flag/2, which the client " <>
           "doesn't have yet (#3199)", [:msb_scheduler_wall_time]}
      ],
      not_run: [
        {"keeps a process running without a pause, which blocks the page until the client " <>
           "can interrupt one (#2311)", [:runtime_update]}
      ],
      own_process: true
    )
  end
end
