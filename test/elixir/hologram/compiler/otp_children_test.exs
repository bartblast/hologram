defmodule Hologram.Compiler.OtpChildrenTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Compiler.CallGraph, only: [otp_vertex: 1, otp_vertex?: 1]
  import Hologram.Compiler.OtpChildren

  alias Hologram.Compiler.Context
  alias Hologram.Compiler.IR
  alias Hologram.Compiler.OtpBehaviours

  defp children(code) do
    code
    |> IR.for_code(%Context{})
    |> list()
  end

  # The calls that the child specs in the given code make, and the given calls, whose module, function
  # and args list are code, or which are :unknown.
  defp start_calls(code) do
    code
    |> IR.for_code(%Context{})
    |> list_start_calls()
  end

  defp calls(calls) do
    Enum.map(calls, fn
      :unknown ->
        :unknown

      {module, function, args, front_args} ->
        [module_ir, function_ir, args_ir] =
          Enum.map([module, function, args], &IR.for_code(&1, %Context{}))

        {module_ir, function_ir, args_ir, front_args}
    end)
  end

  # Code with a module, a function and args next to each other that aren't taken for a start function.
  defp lookalikes do
    [
      # Calls that run the function, or that take an init arg after the module.
      "Task.start_link(MyServer, :start_link, [x])",
      "Agent.update(x, MyServer, :start_link, [y])",
      "GenServer.start_link(MyServer, :start_link, [x])",
      "DynamicSupervisor.start_link(MyServer, :start_link, [x])",
      ":erlang.apply(MyServer, :start_link, [x])",
      ":rpc.parallel_eval([{MyServer, :start_link, [x]}])",
      "Registry.dispatch(x, y, {MyServer, :start_link, [z]})",
      # Args that can be the options of a call.
      "MyModule.child(MyServer, :start_link, trust: true)",
      "module.child(MyServer, :start_link, trust: true)",
      "fun.(MyServer, :start_link, trust: true)",
      "MyModule.child(MyServer, :start_link, args)",
      "MyModule.child(MyServer, :start_link, [x | args])",
      "fun.(MyServer, :start_link, args)",
      # Args that aren't a list.
      "{MyServer, :start_link, 1}",
      "{MyServer, :start_link, %{x: y}}",
      "child(MyServer, :start_link, :my_arg)",
      # A function that is an alias.
      "{A, B, x}",
      "{A, B, [x]}",
      "child(A, B, [x])",
      # An atom that isn't an Erlang module, and one that is, without such a function.
      "{:error, :foo, [x]}",
      "child(:error, :foo, [x])",
      "{:lists, :no_such_function, [x]}",
      "{:lists, :map, [x, y, z]}",
      "{:lists, :map, [x, y, z | args]}",
      # A module or a function that isn't written out.
      "{module, :start_link, [x]}",
      "{MyServer, fun, [x]}",
      "child(module, :start_link, [x])",
      # Elements of a list.
      "[1, :start_link, [x]]"
    ]
  end

  # Code with a start function outside the place of one in a child spec that is written out.
  defp start_places do
    [
      "start = {MyServer, :start_link, [x]}",
      "{:ok, {MyServer, :start_link, [x]}}",
      "%{key => {MyServer, :start_link, [x]}}",
      "%{spec | key => {MyServer, :start_link, [x]}}",
      "[{key, {MyServer, :start_link, [x]}}]",
      "%{id: 1, begin: {MyServer, :start_link, [x]}}",
      "{1, {MyServer, :start_link, [x]}, restart, 5_000, :worker, []}",
      "{1, {MyServer, :start_link, [x]}, :other, 5_000, :worker, []}",
      "Map.put(spec, :start, {MyServer, :start_link, [x]})",
      "child({MyServer, :start_link, [x]})",
      "MyModule.child({MyServer, :start_link, [x]})",
      "child(MyServer, :start_link, [x])",
      "child(1, MyServer, :start_link, [x], y)",
      "MyModule.child(1, MyServer, :start_link, [x], y)",
      "module.child(1, MyServer, :start_link, [x], y)",
      "fun.(1, MyServer, :start_link, [x], y)"
    ]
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

    test "argument of a function that takes a child or a supervisor's module" do
      for code <- [
            "DynamicSupervisor.start_child(x, MyModule)",
            "DynamicSupervisor.start_link(MyModule, x)",
            "DynamicSupervisor.start_link(MyModule, x, y)",
            "Supervisor.child_spec(MyModule, x)",
            "Supervisor.start_child(x, MyModule)",
            "Supervisor.start_link(MyModule, x)",
            "Supervisor.start_link(MyModule, x, y)"
          ] do
        assert {code, children(code)} == {code, [otp_vertex(MyModule)]}
      end
    end

    test "children in a list or in options of a supervisor's function" do
      for code <- [
            "PartitionSupervisor.child_spec(child_spec: MyModule)",
            "PartitionSupervisor.start_link(child_spec: MyModule)",
            "Supervisor.init([MyModule], x)",
            "Supervisor.start_link([MyModule], x)"
          ] do
        assert {code, children(code)} == {code, [otp_vertex(MyModule)]}
      end
    end

    test "other argument of a supervisor's function" do
      for code <- [
            "DynamicSupervisor.start_child(MyModule, x)",
            "DynamicSupervisor.stop(MyModule)",
            "PartitionSupervisor.which_children(MyModule)",
            "Supervisor.start_child(MyModule, x)",
            "Supervisor.stop(MyModule)",
            "Supervisor.terminate_child(x, MyModule)",
            "Supervisor.which_children(MyModule)",
            "Task.Supervisor.async(x, MyModule, :run, [y])",
            "Task.Supervisor.start_child(x, MyModule, :run, [y])"
          ] do
        assert {code, children(code)} == {code, []}
      end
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

    test "label that isn't the one of a log report" do
      assert children("%{label: Supervisor.child_spec(MyServer, [])}") == [otp_vertex(MyServer)]
      assert children("[label: fn -> [{MyServer, x}] end]") == [otp_vertex(MyServer)]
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

    test "not written out" do
      assert children("%{id: 1, start: {MyServer, :start_link, args}}") == []
      assert children("%{id: 1, start: {MyServer, :start_link, [x | args]}}") == []
      assert children("%{id: 1, start: {MyServer, fun, [x]}}") == []
      assert children("%{id: 1, start: {module, :start_link, [x]}}") == []
      assert children("%{id: 1, start: start}") == []
    end

    test "that runs the function its args name" do
      for {start, expected} <- [
            {"{Agent, :start_link, [:my_agent, :init, [x]]}",
             [{Agent, :start_link, 3}, {:my_agent, :init, 1}]},
            {"{Agent, :update, [x, :my_agent, :change, [y]]}",
             [{Agent, :update, 4}, {:my_agent, :change, 2}]},
            {"{Task, :start_link, [:my_task, :run, []]}",
             [{Task, :start_link, 3}, {:my_task, :run, 0}]},
            {"{:proc_lib, :start_link, [:my_server, :init, [x, y], 5_000]}",
             [{:my_server, :init, 2}, {:proc_lib, :start_link, 4}]},
            {"{:erlang, :apply, [:my_server, :init, [x, y]]}",
             [{:erlang, :apply, 3}, {:my_server, :init, 2}]}
          ] do
        assert children("%{id: 1, start: #{start}}") == expected
        assert children("{1, #{start}, :permanent, 5_000, :worker, []}") == expected
      end
    end

    test "that runs a function that runs the one its args name" do
      for {start, expected} <- [
            {"{:proc_lib, :start_link, [:erlang, :apply, [:my_server, :init, [x]]]}",
             [{:erlang, :apply, 3}, {:my_server, :init, 1}, {:proc_lib, :start_link, 3}]},
            {"{:erlang, :apply, [:proc_lib, :start_link, [:my_server, :init, [x]]]}",
             [{:erlang, :apply, 3}, {:my_server, :init, 1}, {:proc_lib, :start_link, 3}]},
            {"{:proc_lib, :start_link, [:timer, :tc, [:erlang, :apply, [:my_server, :init, [x]]]]}",
             [
               {:erlang, :apply, 3},
               {:my_server, :init, 1},
               {:proc_lib, :start_link, 3},
               {:timer, :tc, 3}
             ]}
          ] do
        assert {start, children("%{id: 1, start: #{start}}")} == {start, expected}
      end
    end

    # Agent.update/4 puts the state in front of the args, so the state is the agent of the inner call.
    # The inner Agent is also an element of a list, so it's listed as a child.
    test "that puts an arg in front of the args of a function that runs one" do
      start = "{Agent, :update, [x, Agent, :update, [:my_agent, :change, [y]]]}"

      assert children("%{id: 1, start: #{start}}") == [
               otp_vertex(Agent),
               {Agent, :update, 4},
               {:my_agent, :change, 2}
             ]
    end

    test "whose args don't name the function to run" do
      for args <- [
            "[module, :run, [x]]",
            "[:my_task, fun, [x]]",
            "[:my_task, :run, args]",
            "[:my_task, :run, [x | args]]"
          ] do
        assert children("%{id: 1, start: {:proc_lib, :start_link, #{args}}}") == [
                 {:proc_lib, :start_link, 3}
               ]
      end
    end

    test "call that runs the function its args name" do
      assert children("Task.start_link(:my_task, :run, [x])") == []
    end

    test "outside the place of one in a child spec" do
      for code <- start_places() do
        assert {code, children(code)} == {code, [{MyServer, :start_link, 1}]}
      end
    end

    test "Erlang module outside the place of one in a child spec" do
      assert children("{:lists, :map, [x, y]}") == [{:lists, :map, 2}]
      assert children("child(:lists, :map, [x, y])") == [{:lists, :map, 2}]
      assert children("MyModule.child(:lists, :map, [x, y])") == [{:lists, :map, 2}]
    end

    test "keyword list and empty list as the args of a call" do
      assert children("child(MyServer, :start_link, trust: true)") == [
               {MyServer, :start_link, 1}
             ]

      assert children("MyModule.child(MyServer, :start_link, [])") == [{MyServer, :start_link, 0}]
      assert children("fun.(MyServer, :start_link, [])") == [{MyServer, :start_link, 0}]
    end

    test "that runs the function its args name, outside the place of one in a child spec" do
      expected = [{Task, :start_link, 3}, {:my_task, :run, 1}]

      assert children("start = {Task, :start_link, [:my_task, :run, [x]]}") == expected

      assert children("child(Task, :start_link, [:my_task, :run, [x]])") == expected
    end

    test "tuple written in the args of a call that runs it" do
      assert children("Registry.dispatch(x, y, {MyModule, :run, [[MyServer]]})") ==
               [otp_vertex(MyServer)]

      assert children(":rpc.pmap({MyServer, :run}, [x], y)") == []
    end

    test "that only looks like one" do
      for code <- lookalikes() do
        mfas =
          code
          |> children()
          |> Enum.reject(&otp_vertex?/1)

        assert {code, mfas} == {code, []}
      end
    end
  end

  describe "list/1, servers written in Erlang" do
    test "each start function" do
      for {{module, function, arity} = mfa, {index, kind}} <- OtpBehaviours.start_functions() do
        argument = if kind == :new_handler, do: "{:my_server, y}", else: ":my_server"

        args =
          "x"
          |> List.duplicate(arity)
          |> List.replace_at(index, argument)
          |> Enum.join(", ")

        result = children("#{inspect(module)}.#{function}(#{args})")
        assert {mfa, result} == {mfa, [otp_vertex(:my_server)]}
      end
    end

    test "server with a registered name" do
      assert children(":gen_server.start_link({:local, :my_name}, :my_server, x, [])") ==
               [otp_vertex(:my_server)]
    end

    test "gen_event handler with an id" do
      assert children(":gen_event.add_handler(x, {:my_handler, 1}, y)") ==
               [otp_vertex(:my_handler)]

      assert children(":gen_event.swap_handler(x, {:old, y}, {{:my_handler, 1}, z})") ==
               [otp_vertex(:my_handler)]
    end

    test "Elixir module" do
      assert children(":gen_server.start_link(MyServer, x, [])") == []
      assert children(":gen_statem.start_link({:local, :my_name}, MyServer, x, [])") == []
    end

    test "module from a variable" do
      assert children("GenServer.start_link(x, :my_arg)") == []
      assert children(":gen_event.swap_handler(x, {:old, y}, z)") == []
    end

    test "atom that only names a server module" do
      assert children(":my_server") == []
      assert children("{:my_server, x}") == []
      assert children("GenServer.call(:my_server, x)") == []
      assert children("GenServer.start_link(x, y, name: :my_server)") == []
      assert children(":my_module.start_link(:my_server, x, [])") == []
    end

    test "start function of a child spec" do
      expected = [{GenServer, :start_link, 2}, otp_vertex(:my_server)]

      assert children("%{id: 1, start: {GenServer, :start_link, [:my_server, x]}}") == expected

      assert children(
               "{1, {GenServer, :start_link, [:my_server, x]}, :permanent, 5_000, :worker, []}"
             ) == expected

      assert children("%{id: 1, start: {GenServer, :start_link, [x, :my_arg]}}") ==
               [{GenServer, :start_link, 2}]
    end

    test "start function outside the place of one in a child spec" do
      assert children("start = {:gen_server, :start_link, [:my_server, x, []]}") ==
               [{:gen_server, :start_link, 3}, otp_vertex(:my_server)]

      assert children("child(GenServer, :start_link, [:my_server, x])") ==
               [{GenServer, :start_link, 2}, otp_vertex(:my_server)]
    end

    test "child in the argument of a start function" do
      assert children("GenServer.start_link(:my_server, [MyChild])") ==
               [otp_vertex(MyChild), otp_vertex(:my_server)]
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
        {MyServer, :start_link, [_y]} -> 1
        y when y == {MyServer, :start_link, [1]} -> 2
        z -> {MyServer, :start_link, [_y]} = z
      end
      """

      assert children(code) == []
    end

    test "sorts the vertices and lists each once" do
      assert children("[B, A, {B, x}]") == [otp_vertex(A), otp_vertex(B)]
    end
  end

  test "list/1, start that isn't written out" do
    assert children("%{id: 1, start: start}") == []
    assert children("%{id: 1, start: {:proc_lib, :start_link, args}}") == []

    assert children("%{id: 1, start: {:rpc, :multicall, [nodes, MyServer, fun, [x]]}}") ==
             [otp_vertex(MyServer), {:rpc, :multicall, 4}]
  end

  describe "list_start_calls/1" do
    test "each place a start tuple can be in" do
      for code <- [
            "%{id: 1, start: {MyServer, :start_link, [x]}}",
            "%{spec | start: {MyServer, :start_link, [x]}}",
            "Supervisor.child_spec(MyServer, id: 1, start: {MyServer, :start_link, [x]})",
            "{1, {MyServer, :start_link, [x]}, :permanent, 5_000, :worker, []}",
            "fn -> [%{id: 1, start: {MyServer, :start_link, [x]}}] end"
          ] do
        assert {code, start_calls(code)} ==
                 {code, calls([{"MyServer", ":start_link", "[x]", 0}])}
      end
    end

    test "not written out" do
      for {module, function, args} <- [
            {"module", ":start_link", "[x]"},
            {"MyServer", "fun", "[x]"},
            {"MyServer", ":start_link", "args"},
            {"MyServer", ":start_link", "[x | args]"}
          ] do
        code = "%{id: 1, start: {#{module}, #{function}, #{args}}}"
        assert {code, start_calls(code)} == {code, calls([{module, function, args, 0}])}
      end
    end

    test "start function that runs the function its args name" do
      for {module, function, args} <- [
            {":my_server", ":init", "[x]"},
            {"module", ":init", "[x]"},
            {":my_server", "fun", "[x]"},
            {":my_server", ":init", "args"}
          ] do
        runner_args = "[#{module}, #{function}, #{args}]"
        code = "%{id: 1, start: {:proc_lib, :start_link, #{runner_args}}}"

        assert {code, start_calls(code)} ==
                 {code,
                  calls([
                    {":proc_lib", ":start_link", runner_args, 0},
                    {module, function, args, 0}
                  ])}
      end
    end

    test "start function that puts an arg in front of the args list of the function it runs" do
      assert start_calls("%{id: 1, start: {Agent, :update, [x, module, :change, [y]]}}") ==
               calls([
                 {"Agent", ":update", "[x, module, :change, [y]]", 0},
                 {"module", ":change", "[y]", 1}
               ])
    end

    test ":erlang.apply/3 as the start function" do
      args = "[module, :init, [x]]"

      assert start_calls("%{id: 1, start: {:erlang, :apply, #{args}}}") ==
               calls([{":erlang", ":apply", args, 0}, {"module", ":init", "[x]", 0}])

      assert start_calls("%{id: 1, start: {:erlang, :apply, args}}") ==
               calls([{":erlang", ":apply", "args", 0}, :unknown])
    end

    test "start function that runs a function that runs the one its args name" do
      apply_args = "[module, :init, [x]]"
      tc_args = "[:erlang, :apply, #{apply_args}]"
      runner_args = "[:timer, :tc, #{tc_args}]"

      assert start_calls("%{id: 1, start: {:timer, :tc, #{tc_args}}}") ==
               calls([
                 {":timer", ":tc", tc_args, 0},
                 {":erlang", ":apply", apply_args, 0},
                 {"module", ":init", "[x]", 0}
               ])

      assert start_calls("%{id: 1, start: {:proc_lib, :start_link, #{runner_args}}}") ==
               calls([
                 {":proc_lib", ":start_link", runner_args, 0},
                 {":timer", ":tc", tc_args, 0},
                 {":erlang", ":apply", apply_args, 0},
                 {"module", ":init", "[x]", 0}
               ])
    end

    test "start function that runs a function that isn't written out and may run another one" do
      for {module, function, args} <- [
            {":timer", ":tc", "args"},
            {":timer", ":tc", "[:my_server | args]"},
            {":erlang", ":apply", "args"},
            {"module", ":tc", "[:my_server, :init, [x]]"},
            {":timer", "fun", "[:my_server, :init, [x]]"}
          ] do
        runner_args = "[#{module}, #{function}, #{args}]"
        code = "%{id: 1, start: {:proc_lib, :start_link, #{runner_args}}}"

        assert {code, start_calls(code)} ==
                 {code,
                  calls([
                    {":proc_lib", ":start_link", runner_args, 0},
                    {module, function, args, 0},
                    :unknown
                  ])}
      end
    end

    test "start function that isn't written out and may run the function its args name" do
      for args <- ["args", "[:my_server | args]"] do
        assert start_calls("%{id: 1, start: {:proc_lib, :start_link, #{args}}}") ==
                 calls([{":proc_lib", ":start_link", args, 0}, :unknown])
      end

      assert start_calls("%{id: 1, start: {module, :start_link, [:my_server, :init, [x]]}}") ==
               calls([{"module", ":start_link", "[:my_server, :init, [x]]", 0}, :unknown])

      assert start_calls("%{id: 1, start: {module, fun, args}}") ==
               calls([{"module", "fun", "args", 0}, :unknown])

      assert start_calls("%{id: 1, start: {:proc_lib, fun, [:my_server, :init, [x]]}}") ==
               calls([{":proc_lib", "fun", "[:my_server, :init, [x]]", 0}, :unknown])

      assert start_calls("%{id: 1, start: {module, :start_link, [x]}}") ==
               calls([{"module", ":start_link", "[x]", 0}])
    end

    test "start function with two forms, with the function it runs in a variable" do
      runner_args = "[nodes, MyServer, fun, [x]]"

      assert start_calls("%{id: 1, start: {:rpc, :multicall, #{runner_args}}}") ==
               calls([
                 {":rpc", ":multicall", runner_args, 0},
                 {"nodes", "MyServer", "fun", 0},
                 {"MyServer", "fun", "[x]", 0}
               ])
    end

    test "start function that takes the function it runs in a tuple, with the tuple in a variable" do
      runner_args = "[registry, key, target]"

      assert start_calls("%{id: 1, start: {Registry, :dispatch, #{runner_args}}}") ==
               calls([{"Registry", ":dispatch", runner_args, 0}, :unknown])
    end

    test "expression that can give a start tuple" do
      for start <- ["start", "start(x)", "MyServer.start(x)", "case x do y -> y end", "x.start"],
          code <- ["%{id: 1, start: #{start}}", "{1, #{start}, :permanent, 5_000, :worker, []}"] do
        assert {code, start_calls(code)} == {code, [:unknown]}
      end
    end

    test "literal that isn't a tuple of three elements" do
      for start <- [
            "nil",
            "1",
            "1.0",
            ~s("start"),
            "[MyServer, :start_link, [x]]",
            "%{module: MyServer}",
            "fn -> x end",
            "{MyServer, :start_link}",
            "{MyServer, :start_link, [x], y}"
          ] do
        code = "%{id: 1, start: #{start}}"
        assert {code, start_calls(code)} == {code, []}
      end
    end

    test "outside the place of a start tuple in a child spec" do
      for code <- start_places() do
        assert {code, start_calls(code)} ==
                 {code, calls([{"MyServer", ":start_link", "[x]", 0}])}
      end
    end

    test "outside the place of a start tuple in a child spec, with args that aren't written out" do
      for {module, function} <- [{"MyServer", ":start_link"}, {":lists", ":map"}],
          args <- ["args", "args(x)", "[x | args]"],
          code <- ["{#{module}, #{function}, #{args}}", "child(#{module}, #{function}, #{args})"] do
        assert {code, start_calls(code)} == {code, calls([{module, function, args, 0}])}
      end
    end

    test "Erlang module that exports the function with more args" do
      for code <- ["{:lists, :map, [x]}", "child(:lists, :map, [x])"] do
        assert {code, start_calls(code)} == {code, calls([{":lists", ":map", "[x]", 0}])}
      end
    end

    test "start function that is an alias, in the place of a start tuple" do
      assert start_calls("%{id: 1, start: {A, B, [x]}}") == calls([{"A", "B", "[x]", 0}])
    end

    test "code that only looks like a start function" do
      for code <- lookalikes() do
        assert {code, start_calls(code)} == {code, []}
      end
    end

    test "code that isn't a start function" do
      assert start_calls("[MyServer, {MyServer, x}]") == []
      assert start_calls("MyServer.start_link(x)") == []
    end

    test "patterns and guards" do
      code = """
      case x do
        %{start: {MyServer, :start_link, [_y]}} -> 1
        y when y == %{start: {MyServer, :start_link, [1]}} -> 2
        z -> fn %{start: {MyServer, :start_link, _y}} -> z end
        {MyServer, :start_link, _y} -> 3
        y when y == {MyServer, :start_link, [1]} -> 4
        z -> {MyServer, :start_link, _y} = z
      end
      """

      assert start_calls(code) == []
    end

    test "keeps the order and the repeats" do
      code = """
      [
        %{id: 1, start: {B, :start_link, [x]}},
        %{id: 2, start: {A, :start_link, [x]}},
        %{id: 3, start: {B, :start_link, [x]}}
      ]
      """

      assert start_calls(code) ==
               calls([
                 {"B", ":start_link", "[x]", 0},
                 {"A", ":start_link", "[x]", 0},
                 {"B", ":start_link", "[x]", 0}
               ])
    end
  end
end
