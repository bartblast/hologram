defmodule Hologram.Conformance.Elixir.AgentTest do
  use Hologram.Test.StdlibCase, async: false

  test "agent_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "agent_test"}, tmp_dir,
      # - Agent.Server, :gen_server: ":sys.change_code/4 with mfa" has :sys call the code change
      #   functions of these modules, which it holds in variables.
      called: [Agent.Server, :gen_server],
      failing: [
        {"defines a module, which the client can't do yet (#3287)",
         [:"test generates child_spec/1"]},
        {"asks for the priority of a process, which the client doesn't have yet (#2312)",
         [:"test start_link/2 with spawn_opt"]}
      ]
    )
  end
end
