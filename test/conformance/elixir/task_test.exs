defmodule Hologram.Conformance.Elixir.TaskTest do
  use Hologram.Test.StdlibCase, async: false

  test "task_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "task_test"}, tmp_dir,
      failing: [
        {"await a task made in Elixir, which the client can't do yet (#3154)",
         [
           :"doctest Task.await/2 (2)",
           :"test async with $callers",
           :"test async/3",
           :"test await/2 exits on :noconnection",
           :"test await/2 exits on :noconnection from named monitor",
           :"test await/2 exits on normal exit",
           :"test await/2 exits on task error",
           :"test await/2 exits on task exit",
           :"test await/2 exits on task throw",
           :"test await/2 exits on task undef function error",
           :"test await/2 exits on task undef module error",
           :"test completed/1"
         ]},
        {"defines a module, which the client can't do yet (#3287)",
         [:"test generates child_spec/1"]},
        {"change the logger's filters, which needs the logger's server, which the client " <>
           "doesn't have yet (#3219)",
         [
           :"test default :logger reporter logs a terminated task",
           :"test default :logger reporter logs a terminated task with a process label"
         ]}
      ]
    )
  end
end
