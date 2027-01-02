defmodule Hologram.Conformance.Elixir.SupervisorTest do
  use Hologram.Test.StdlibCase, async: false

  test "supervisor_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "supervisor_test"}, tmp_dir,
      failing: [
        {"defines a module, which the client can't do yet (#3287)",
         [:"test generates child_spec/1"]}
      ],
      not_run: [
        {"looks for a name in a loop that never waits, which blocks the other processes until " <>
           "the client can preempt it (#2311)", [:"test start_link/2"]}
      ]
    )
  end
end
