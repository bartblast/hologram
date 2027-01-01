defmodule Hologram.Conformance.ERTS.BifSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "bif_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "bif_SUITE"}, tmp_dir,
      failing: [
        {"ask the BEAM for the list of its C functions, which the client doesn't have",
         [:erl_bif_types, :guard_bifs_in_erl_bif_types]},
        {"ask the BEAM for the list of its C functions, which the client doesn't have, and past " <>
           "that read BEAM files, which the client can't do yet (#1532) and the browser doesn't " <>
           "have", [:improper_bif_stubs, :shadow_comments, :specs]},
        {"calls module_info/1 on every loaded module, which works on the client only for the " <>
           "modules that the page's code names in such a call, and past that asks the BEAM for " <>
           "the list of its C functions, which the client doesn't have", [:is_builtin]},
        {"calls halt/2, which the client doesn't have, and past that starts another node, " <>
           "which the client can't do", [:erlang_halt]},
        {"needs a port, and the client has none", [:min_max]},
        {"reads a process's priority with process_info/2, which the client can't do yet " <>
           "(#2312)", [:verify_middle_queue_save]},
        {"asks for the number of dirty schedulers, which the client doesn't have",
         [:group_leader_prio_dirty]},
        {"traces calls, which the client can't do yet (#2329)",
         [:error_stacktrace_during_call_trace]},
        {"starts another node, which the client can't do",
         [:display, :erl_crash_dump_bytes, :halt_flush_timeout, :node_1]}
      ],
      not_run: [
        {"spawn processes that run without end, which block the page until the client can " <>
           "preempt them (#2311)",
         [:group_leader_prio, :is_process_alive, :is_process_alive_signal_from]}
      ]
    )
  end
end
