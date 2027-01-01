defmodule Hologram.Conformance.ERTS.NodeContainerSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "node_container_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "node_container_SUITE"}, tmp_dir,
      failing: [
        {"starts another node, which the client can't do",
         [
           :dist_entry_gc,
           :dist_link_refc,
           :dist_monitor_refc,
           :huge_ref,
           :iter_max_procs,
           :node_controller_refc,
           :persistent_term,
           :round_trip_eq
         ]},
        {"needs a port, and the client has none", [:cmp, :term_to_binary_to_term_eq]},
        {"lists the processes, which the client can't do yet (#2312)", [:ref_eq]},
        {"looks at the BEAM's internal state, which the client doesn't have",
         [:ets_refc, :magic_ref, :match_spec_refc, :pid_wrap, :port_wrap, :timer_refc]},
        {"expects a node that nothing refers to any more to leave the known nodes, which the " <>
           "client never does, and past that looks at the BEAM's internal state, which the " <>
           "client doesn't have", [:node_table_gc]}
      ],
      own_process: true
    )
  end
end
