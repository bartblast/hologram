defmodule Hologram.Compiler.OtpChildrenTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Compiler.CallGraph, only: [otp_vertex: 1]
  import Hologram.Compiler.OtpChildren

  alias Hologram.Compiler.Context
  alias Hologram.Compiler.IR

  defp children(code) do
    code
    |> IR.for_code(%Context{})
    |> list()
  end

  describe "list/1, modules" do
    test "element of a list" do
      assert children("[MyServer, x]") == [otp_vertex(MyServer)]
    end

    test "element of a list with a tail" do
      assert children("[A, B | rest]") == [otp_vertex(A), otp_vertex(B)]
    end

    test "module with an arg" do
      assert children("[{MyServer, x}]") == [otp_vertex(MyServer)]
      assert children("{MyServer, x}") == [otp_vertex(MyServer)]
    end

    test "Task and Agent with a function" do
      assert children("[{Task, fn -> :ok end}, {Agent, fn -> 0 end}]") == [
               otp_vertex(Agent),
               otp_vertex(Task)
             ]
    end

    test "argument of a function of a supervisor module" do
      assert children("DynamicSupervisor.start_child(sup, MyServer)") == [otp_vertex(MyServer)]
      assert children("PartitionSupervisor.child_spec(MyServer)") == [otp_vertex(MyServer)]
      assert children("Supervisor.start_link(MySupervisor, x)") == [otp_vertex(MySupervisor)]
      assert children("Task.Supervisor.child_spec(MyServer)") == [otp_vertex(MyServer)]
    end

    test "value of a :child_spec key" do
      assert children("[child_spec: MyServer, name: :my_name]") == [otp_vertex(MyServer)]
      assert children("%{child_spec: MyServer, name: :my_name}") == [otp_vertex(MyServer)]

      assert children("{PartitionSupervisor, child_spec: {MyServer, x}, name: :my_name}") == [
               otp_vertex(MyServer),
               otp_vertex(PartitionSupervisor)
             ]
    end

    test "module named for another reason" do
      assert children("%Task{owner: x, pid: x, ref: x, mfa: x}") == []
      assert children("x = MyServer") == []
      assert children("GenServer.start_link(MyServer, x)") == []
      assert children("%{MyServer => 1, server: MyServer}") == []
      assert children("{:ok, MyServer}") == []
      assert children("{MyServer, x, y}") == []
    end

    test "label of a log report" do
      assert children("%{label: {Task.Supervisor, :terminating}, report: x}") == []
      assert children("[label: {Task.Supervisor, :terminating}]") == []
    end

    test "atom that isn't an alias" do
      assert children("[:my_server, {:my_server, x}]") == []
      assert children("Supervisor.start_child(:my_supervisor, x)") == []
    end
  end

  describe "list/1, start functions" do
    test "child spec map" do
      assert children("%{id: 1, start: {MyServer, :start_link, [x, y]}}") == [
               {MyServer, :start_link, 2}
             ]
    end

    test "child spec map with no args" do
      assert children("%{id: 1, start: {MyServer, :start_link, []}}") == [
               {MyServer, :start_link, 0}
             ]
    end

    test "Erlang module" do
      assert children("%{id: 1, start: {:my_server, :start_link, [x]}}") == [
               {:my_server, :start_link, 1}
             ]
    end

    test "map update" do
      assert children("%{spec | start: {MyServer, :start_link, [x]}}") == [
               {MyServer, :start_link, 1}
             ]
    end

    test "overrides of Supervisor.child_spec/2" do
      assert children(
               "Supervisor.child_spec(MyServer, id: 1, start: {MyServer, :start_link, [x, y]})"
             ) == [otp_vertex(MyServer), {MyServer, :start_link, 2}]
    end

    test "6-tuple" do
      for restart <- [:permanent, :temporary, :transient] do
        code = "{1, {MyServer, :start_link, [x]}, #{inspect(restart)}, 5000, :worker, :dynamic}"

        assert children(code) == [{MyServer, :start_link, 1}]
      end
    end

    test "6-tuple that isn't a child spec" do
      assert children("{1, {MyServer, :start_link, [x]}, :other, 5000, :worker, :dynamic}") == []
    end

    test "not written out" do
      assert children("%{id: 1, start: {MyServer, :start_link, args}}") == []
      assert children("%{id: 1, start: {MyServer, :start_link, [x | args]}}") == []
      assert children("%{id: 1, start: {MyServer, fun, [x]}}") == []
      assert children("%{id: 1, start: {module, :start_link, [x]}}") == []
      assert children("%{id: 1, start: start}") == []
    end

    test "under another key" do
      assert children("%{id: 1, stop: {MyServer, :stop, [x]}}") == []
    end
  end

  describe "list/1, places" do
    test "nested code" do
      code = """
      case x do
        1 -> fn -> [A] end
        2 -> for y <- [B], do: y
        3 -> with {:ok, y} <- fun([C]), do: y
        4 -> try do x catch :exit, _y -> [D] end
        5 -> y = [E]
        6 -> for y <- x, reduce: [F] do z -> [{G, y} | z] end
      end
      """

      assert children(code) == Enum.map([A, B, C, D, E, F, G], &otp_vertex/1)
    end

    test "patterns and guards" do
      code = """
      case x do
        {MyServer, _y} -> 1
        y when y == {MyServer, 1} -> 2
        z -> [MyServer] = z
        z -> fn {MyServer, _y} -> z end
        z -> for {MyServer, y} <- z, do: y
        z -> for y <- z, reduce: z do {MyServer, _y} -> y end
        z -> with {MyServer, y} <- z, do: y
        z -> try do z catch :exit, {MyServer, _y} -> z end
      end
      """

      assert children(code) == []
    end

    test "sorts the vertices and lists each once" do
      assert children("[B, A, {B, x}]") == [otp_vertex(A), otp_vertex(B)]
    end
  end
end
