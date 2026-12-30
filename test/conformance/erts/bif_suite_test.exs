defmodule Hologram.Conformance.ERTS.BifSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "bif_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "bif_SUITE"}, tmp_dir,
      failing: [
        {"asks the BEAM for the list of its C functions, which the client doesn't have",
         [:improper_bif_stubs, :specs]},
        {"asks the code server, which the client doesn't have (#2318), for a module or for " <>
           "all the loaded ones, and past that asks the BEAM for the list of its C " <>
           "functions, which the client doesn't have",
         [:erl_bif_types, :guard_bifs_in_erl_bif_types, :is_builtin, :shadow_comments]},
        {"asks the code server, which the client doesn't have (#2318), for the module's " <>
           "docs, and past that needs its BEAM file, which the browser doesn't have",
         [:doctests]},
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
        {"asks for the number of dirty schedulers, which the client doesn't have",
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
