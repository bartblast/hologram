defmodule Hologram.Conformance.ERTS.BifSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "bif_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "bif_SUITE"}, tmp_dir,
      failing: [
        {"ask the BEAM for the list of its C functions, which the client doesn't have",
         [:erl_bif_types, :guard_bifs_in_erl_bif_types]},
        {"ask the BEAM for the list of its C functions, which the client doesn't have, and past " <>
           "that open BEAM files, which the client can't do yet (#3184) and the browser doesn't " <>
           "have", [:improper_bif_stubs, :shadow_comments, :specs]},
        {"calls module_info/1 on every loaded module, which works on the client only for the " <>
           "modules that the page's code names in such a call, and past that asks the BEAM for " <>
           "the list of its C functions, which the client doesn't have", [:is_builtin]},
        {"calls halt/2, which the client doesn't have, and past that starts another node, " <>
           "which the client can't do", [:erlang_halt]},
        {"needs a port, and the client has none", [:min_max]},
        {"wait for a message, which a case can't do until it runs in its own process (#2996)",
         [
           :error_stacktrace,
           :group_leader_prio,
           :otp_7526,
           :process_info_blast,
           :verify_middle_queue_save
         ]},
        {"waits for a message, which a case can't do until it runs in its own process (#2996), " <>
           "and past that runs processes on dirty schedulers, which the client doesn't have",
         [:group_leader_prio_dirty]},
        {"traces calls, which the client can't do yet (#2329)",
         [:error_stacktrace_during_call_trace]},
        {"starts another node, which the client can't do",
         [:display, :erl_crash_dump_bytes, :halt_flush_timeout, :node_1]}
      ],
      not_run: [
        {"spawns a process that runs without end, which blocks the page until the client " <>
           "can preempt it (#2311)", [:is_process_alive, :is_process_alive_signal_from]}
      ]
    )
  end
end
