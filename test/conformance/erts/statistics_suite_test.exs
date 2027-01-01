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
        {"asks for the BEAM's statistics, which the client doesn't have yet (#2312), and past " <>
           "that runs processes on dirty schedulers, which it doesn't have either",
         [:msb_scheduler_wall_time, :scheduler_wall_time, :scheduler_wall_time_all]}
      ],
      not_run: [
        {"keeps a process running without a pause, which blocks the page until the client " <>
           "can interrupt one (#2311)", [:run_queue_one, :runtime_update]}
      ],
      own_process: true
    )
  end
end
