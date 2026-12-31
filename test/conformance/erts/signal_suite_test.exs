defmodule Hologram.Conformance.ERTS.SignalSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "signal_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "signal_SUITE"}, tmp_dir,
      failing:
        [
          {"starts another node, which the client can't do",
           [
             :busy_dist_demonitor_signal,
             :busy_dist_down_signal,
             :busy_dist_exit_signal,
             :busy_dist_spawn_reply_signal,
             :busy_dist_unlink_ack_signal,
             :kill2killed,
             :monitor_named_order_remote,
             :monitor_nodes_order,
             :priority_messages_hopefull_encoding,
             :priority_messages_old_nodes,
             :xm_sig_order
           ]},
          {"lists the processes, which the client can't do yet (#2312)",
           [
             :contended_signal_handling,
             :dirty_signal_handling_race,
             :dirty_signal_handling_race_dirty_access
           ]},
          {"asks for details of a process that the client doesn't have yet (#2312)",
           [
             :priority_messages_alias_enable_disable,
             :priority_messages_link_enable_disable,
             :priority_messages_monitor_enable_disable,
             :priority_messages_order
           ]},
          {"traces processes, which the client can't do yet (#2329)",
           [
             :move_msgs_off_heap_signal_basic,
             :move_msgs_off_heap_signal_exit,
             :move_msgs_off_heap_signal_recv,
             :move_msgs_off_heap_signal_recv_exit,
             :parallel_signal_enqueue_race_1,
             :simultaneous_signals_basic,
             :simultaneous_signals_exit,
             :simultaneous_signals_recv,
             :simultaneous_signals_recv_exit
           ]},
          {"tests the BEAM's dirty schedulers, which the client doesn't have",
           [:dirty_schedule, :dirty_signal_handling]},
          {"measures how the BEAM shares terms in memory with erts_debug:size_shared/1, " <>
             "which the client doesn't have",
           [
             :copy_literal_area_signal_basic,
             :copy_literal_area_signal_exit,
             :copy_literal_area_signal_recv,
             :copy_literal_area_signal_recv_exit,
             :copy_literal_area_signal_registers
           ]}
        ] ++
          from_otp("28.5.0.6", [
            {"asks for details of a process that the client doesn't have yet (#2312)",
             [:priority_messages_qmarkers]}
          ]),
      not_run: [
        {"keeps a process running without a pause, which blocks the page until the client " <>
           "can interrupt one (#2311)", [:unlink_exit]}
      ],
      own_process: true
    )
  end
end
