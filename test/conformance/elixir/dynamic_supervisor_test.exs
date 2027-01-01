defmodule Hologram.Conformance.Elixir.DynamicSupervisorTest do
  use Hologram.Test.StdlibCase, async: false

  test "dynamic_supervisor_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "dynamic_supervisor_test"}, tmp_dir,
      # - DynamicSupervisor, :gen_server: the "code_change/3" tests have :sys call the code change
      #   functions of these modules, which it holds in variables.
      # - Registry: a name given as a via tuple is looked up through the module in the tuple.
      called: [DynamicSupervisor, Registry, :gen_server],
      failing: [
        {"defines a module, which the client can't do yet (#3287)",
         [:"test use/2 generates child_spec/1"]},
        {"asks for the priority of a process, which the client doesn't have yet (#2312)",
         [:"test start_link/3 with spawn_opt"]}
      ],
      not_run: [
        {"restart a child in a loop that never waits, which blocks the other processes until " <>
           "the client can preempt it (#2311)",
         [
           :"test start_child/2 child is restarted with different values",
           :"test start_child/2 restarting on init children counted in max_children"
         ]}
      ]
    )
  end
end
