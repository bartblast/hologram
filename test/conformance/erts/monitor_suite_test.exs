defmodule Hologram.Conformance.ERTS.MonitorSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "monitor_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "monitor_SUITE"}, tmp_dir,
      failing: [
        {"asks for details of a process that the client doesn't have yet (#2312)",
         [:list_cleanup]},
        {"starts another node, which the client can't do",
         [
           :demon_3,
           :demon_e_1,
           :demonitor_flush,
           :mixer,
           :mon_2,
           :mon_e_1,
           :monitor_time_offset,
           :remote_remove_monitor
         ]}
      ],
      not_run: [
        {"keeps a process running without a pause, which blocks the page until the client " <>
           "can interrupt one (#2311)", [:named_down]}
      ],
      own_process: true
    )
  end
end
