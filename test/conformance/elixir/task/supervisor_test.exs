defmodule Hologram.Conformance.Elixir.Task.SupervisorTest do
  use Hologram.Test.StdlibCase, async: false

  test "task/supervisor_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "task/supervisor_test"}, tmp_dir,
      # Registry: a name given as a via tuple is looked up through the module in the tuple.
      called: [Registry],
      failing: [
        {"asks for the priority of a process, which the client doesn't have yet (#2312)",
         [:"test start with spawn_opt"]},
        {"await a task made in Elixir, which the client can't do yet (#3154)",
         [
           :"test async/1 with $callers",
           :"test async/3",
           :"test async_nolink/3",
           :"test await/1 exits on task error",
           :"test await/1 exits on task exit",
           :"test await/1 exits on task throw"
         ]}
      ]
    )
  end
end
