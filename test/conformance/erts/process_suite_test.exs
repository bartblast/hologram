defmodule Hologram.Conformance.ERTS.ProcessSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "process_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "process_SUITE"}, tmp_dir,
      case_timeout: 60_000,
      failing:
        [
          {"starts another node, which the client can't do",
           [
             :alias_bif,
             :command_line_max_heap_size,
             :demonitor_aliasmonitor,
             :dist_frag_alias,
             :dist_frag_unaliased,
             :dist_spawn_arg_list_mixup,
             :dist_spawn_monitor,
             :dist_unlink_ack_exit_leak,
             :down_aliasmonitor,
             :monitor_alias,
             :monitor_tag,
             :process_info_other_dist_msg,
             :process_info_smoke_all,
             :processes_small_tab,
             :processes_term_proc_list,
             :spawn_against_ei_node,
             :spawn_against_new_node,
             :spawn_monitor_alias,
             :spawn_request_abandon_bif,
             :spawn_request_bif,
             :spawn_request_link_child_exit,
             :spawn_request_link_parent_exit_nodedown,
             :spawn_request_monitor_child_exit,
             :spawn_request_monitor_demonitor,
             :spawn_request_reply_option
           ]},
          {"asks for details of a process that the client doesn't have yet (#2312)",
           [
             :otp_4725,
             :process_flag_badarg,
             :process_flag_fullsweep_after,
             :process_flag_heap_size,
             :process_info_dict_lookup,
             :process_info_garbage_collection,
             :process_info_label,
             :process_info_other,
             :process_info_other_msg,
             :process_info_parent,
             :process_info_self_msgq_len_more,
             :spawn_opt_heap_size,
             :t_exit_2_other_normal,
             :t_process_info
           ]},
          {"lists the processes, which the client can't do yet (#2312)",
           [:garbage_collect, :spawn_huge_arglist]},
          {"calls the logger process, which the client doesn't have",
           [:spawn_opt_max_heap_size, :trap_exit_badarg]},
          {"counts the reductions a process uses, which the client doesn't do yet (#2311)",
           [:bump_reductions]},
          {"traces processes, which the client can't do yet (#2329)", [:yield2]},
          {"asks for system info that the client doesn't have yet (#3234)",
           [:processes_iter, :processes_this_tab, :system_task_failed_enqueue, :yield]},
          {"looks at the BEAM's internal state, which the client doesn't have",
           [
             :gc_request_blast_when_gc_disabled,
             :gc_request_when_gc_disabled,
             :process_info_2_list,
             :processes_apply_trap,
             :processes_gc_trap,
             :processes_last_call_trap,
             :spawn_request_link_parent_exit,
             :spawn_request_link_parent_exit_compound_reason
           ]},
          {"checks if a process runs old code, which the client can't do yet (#2318)",
           [:otp_16436]},
          {"sends the BEAM's system tasks made only for its tests, which the client doesn't have",
           [:otp_16642]},
          {"suspends a process, which the client can't do yet (#3197)",
           [:suspend_process_pausing_proc_timer]}
        ] ++
          from_otp("28.5.0.6", [
            {"starts another node, which the client can't do", [:monitor_time_offset_alias]}
          ]) ++
          from_otp(29, [
            {"suspends a process, which the client can't do yet (#3197)",
             [
               :suspend_process_bif_timer_on_suspended,
               :suspend_process_pausing_bif_timer,
               :suspend_process_pausing_bif_timer_mass,
               :suspend_process_pausing_bif_timer_multi_suspend,
               :suspend_process_pausing_proc_timer_multi_suspend
             ]}
          ]),
      not_run: [
        # TODO: in #2311, take these cases off this list, so that they run again. low_prio also needs
        # the scheduler to give low priority processes about 1/8 of the turns of normal ones. If it
        # doesn't by then, move low_prio to :failing with that as the reason.
        {"keeps a process running without a pause, which blocks the page until the client " <>
           "can interrupt one (#2311)",
         [
           :exit_twice,
           :garb_other_running,
           :low_prio,
           :no_priority_inversion,
           :no_priority_inversion2,
           :otp_6237,
           :process_info_lock_reschedule,
           :process_info_lock_reschedule3,
           :process_info_self_signal
         ]},
        {"starts a node of an older OTP release, which the client can't do",
         [:spawn_against_old_node]},
        {"waits for the BEAM's system tasks made only for its tests, which the client " <>
           "doesn't have", [:system_task_blast]},
        {"waits for a process that it can't suspend on the client yet (#3197)",
         [:system_task_on_suspended]},
        {"spawns processes without a pause for 3 minutes, to use up the BEAM's PIDs, " <>
           "which crashes the tab", [:no_pid_wrap]}
      ],
      own_process: true
    )
  end
end
