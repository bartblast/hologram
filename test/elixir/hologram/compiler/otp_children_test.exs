defmodule Hologram.Compiler.OtpChildrenTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Compiler.CallGraph, only: [otp_vertex: 1, otp_vertex?: 1, server_vertex: 1]
  import Hologram.Compiler.OtpChildren

  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.Context
  alias Hologram.Compiler.IR
  alias Hologram.Compiler.OtpBehaviours

  # The arities that a start function with the given module, name and args list, which are code, can have.
  defp arities(module \\ "MyServer", function \\ ":start_link", args) do
    [module_ir, function_ir, args_ir] =
      Enum.map([module, function, args], &IR.for_code(&1, %Context{}))

    start_arities(module_ir, function_ir, args_ir)
  end

  defp children(code) do
    code
    |> IR.for_code(%Context{})
    |> list()
  end

  # The vertices of the given function with each of the given arities.
  defp mfas(module, function, arities), do: Enum.map(arities, &{module, function, &1})

  # The arities of the given function that run only on the server. The module and the function are code.
  defp server_only_arities_of(module, function) do
    server_only_arities(
      IR.for_code(module, %Context{}),
      IR.for_code(function, %Context{})
    )
  end

  # The start functions listed for the given code, without its children and servers.
  defp start_functions(code) do
    code
    |> children()
    |> Enum.reject(&otp_vertex?/1)
  end

  # The calls that the start functions in the given code make, and the given calls, whose module,
  # function and args list are code, or which are :unknown.
  defp start_calls(code) do
    code
    |> IR.for_code(%Context{})
    |> list_start_calls()
  end

  defp calls(calls) do
    Enum.map(calls, fn
      :unknown ->
        :unknown

      {kind, module, function, args, front_args} ->
        [module_ir, function_ir, args_ir] =
          Enum.map([module, function, args], &IR.for_code(&1, %Context{}))

        {kind, {module_ir, function_ir, args_ir, front_args}}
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
      # A function with a name that doesn't start with "start".
      "{MyServer, :charge, [x]}",
      "{MyServer, :charge, args}",
      "{MyServer, :charge, [x | args]}",
      "{MyServer, :restart_link, [x]}",
      "{MyServer, :init, [x, y, z]}",
      "{:lists, :map, [x, y]}",
      "Map.put(spec, :start, {MyServer, :charge, [x]})",
      "child({MyServer, :charge, [x]})",
      "child(MyServer, :charge, [x])",
      "child(MyServer, :charge, args)",
      "MyModule.child(MyServer, :charge, [x])",
      "module.child(MyServer, :charge, [x])",
      "fun.(MyServer, :charge, [x])",
      # An atom that isn't an Erlang module, and one that is, without such a function.
      "{:error, :start_failed, [x]}",
      "child(:error, :start_failed, [x])",
      "{:supervisor, :start_no_such_function, [x]}",
      "{:supervisor, :start_child, [x, y, z]}",
      "{:supervisor, :start_child, [x, y, z | args]}",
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

  # The code of a tuple of OtpBehaviours.switch_tuples/0, with the given code as the element that holds the
  # module and as each of the other ones.
  defp switch_tuple({tag, size}, index, module, other) do
    elements =
      other
      |> List.duplicate(size - 2)
      |> List.insert_at(index - 1, module)
      |> Enum.join(", ")

    "{:#{tag}, #{elements}}"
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
            "Supervisor.child_spec(MyModule, x)",
            "Supervisor.start_child(x, MyModule)"
          ] do
        assert {code, children(code)} == {code, [otp_vertex(MyModule)]}
      end

      for code <- [
            "DynamicSupervisor.start_link(MyModule, x)",
            "DynamicSupervisor.start_link(MyModule, x, y)",
            "Supervisor.start_link(MyModule, x)",
            "Supervisor.start_link(MyModule, x, y)"
          ] do
        assert {code, children(code)} == {code, [otp_vertex(MyModule), server_vertex(MyModule)]}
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

    test "right side of a match" do
      for code <- [
            "x = MyServer",
            "x = y = MyServer",
            "x = (y.(); MyServer)",
            "with x = MyServer, do: [x]",
            "with x <- MyServer, do: [x]"
          ] do
        assert {code, children(code)} == {code, [otp_vertex(MyServer)]}
      end
    end

    test "result of a branch" do
      for code <- [
            "case x do 1 -> A; _y -> B end",
            "cond do x -> A; true -> B end",
            "with {:ok, _y} <- x, do: A, else: (_z -> B)",
            "try do A rescue _e -> B end",
            "try do A catch :exit, _y -> B end",
            "try do x else 1 -> A; _y -> B end",
            "receive do :a -> A after 10 -> B end",
            "case x do 1 -> (y.(); A); _z -> (y.(); B) end"
          ] do
        assert {code, children(code)} == {code, [otp_vertex(A), otp_vertex(B)]}
      end
    end

    test "result of a nested branch" do
      code = """
      x =
        case y do
          1 ->
            cond do
              z -> A
              true -> with {:ok, _v} <- z, do: B
            end

          2 ->
            try do
              C
            after
              z.()
            end
        end
      """

      assert children(code) == [otp_vertex(A), otp_vertex(B), otp_vertex(C)]
    end

    test "result of an anonymous function" do
      assert children("fn -> MyServer end") == [otp_vertex(MyServer)]

      assert children("fn 1 -> A; _x -> (y.(); B) end") == [otp_vertex(A), otp_vertex(B)]
    end

    test "result of a function" do
      ir =
        IR.for_code("def my_fun(x), do: (x.(); MyServer)", %Context{module: MyModule})

      assert %IR.FunctionDefinition{} = ir
      assert list(ir) == [otp_vertex(MyServer)]
    end

    test "what a for gives for each element" do
      assert children("for _x <- y, do: MyServer") == [otp_vertex(MyServer)]

      assert children("for x <- y, reduce: 1 do _z -> MyServer end") == [otp_vertex(MyServer)]
    end

    test "argument of a local call" do
      assert children("child(MyServer)") == [otp_vertex(MyServer)]
      assert children("child(x, MyServer, y)") == [otp_vertex(MyServer)]
    end

    test "argument of a call that isn't a local one" do
      assert children("MyModule.child(MyServer)") == []
      assert children("module.child(MyServer)") == []
      assert children("fun.(MyServer)") == []
    end

    test "module of a call" do
      assert children("x = MyServer.get(y)") == []
      assert children("child(MyServer.get(y))") == []
      assert children("fn -> MyServer.get(x) end") == []
    end

    test "option of a local call" do
      assert children("child(name: MyServer)") == []
      assert children("child(x, %{name: MyServer})") == []
    end

    test "value that code doesn't give as its result" do
      for code <- [
            "x = (MyServer; y)",
            "try do x after MyServer end",
            "case MyServer do x -> x end",
            "cond do MyServer -> x end"
          ] do
        assert {code, children(code)} == {code, []}
      end
    end

    test "module named for another reason" do
      assert children("%Task{owner: x, pid: x, ref: x, mfa: x}") == []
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
      assert children("%{id: 1, start: {MyServer, :start_link, [x, y]}}") ==
               mfas(MyServer, :start_link, 2..8)
    end

    test "child spec map with no args" do
      assert children("%{id: 1, start: {MyServer, :start_link, []}}") ==
               mfas(MyServer, :start_link, 0..8)
    end

    test "child spec map with as many args as a start function can have, or more" do
      for arity <- [8, 9] do
        args = Enum.map_join(1..arity, ", ", fn _index -> "x" end)

        assert children("%{id: 1, start: {MyServer, :start_link, [#{args}]}}") ==
                 [{MyServer, :start_link, arity}]
      end
    end

    test "child spec map with args that aren't written out" do
      for args <- ["args", "args(x)", "[x] ++ args"] do
        code = "%{id: 1, start: {MyServer, :start_link, #{args}}}"
        assert {code, children(code)} == {code, mfas(MyServer, :start_link, 0..8)}
      end
    end

    test "child spec map with an args list whose tail isn't written out" do
      assert children("%{id: 1, start: {MyServer, :start_link, [x | args]}}") ==
               mfas(MyServer, :start_link, 1..8)

      assert children("%{id: 1, start: {MyServer, :start_link, [x, y | args]}}") ==
               mfas(MyServer, :start_link, 2..8)
    end

    test "child spec map with args that aren't a list" do
      assert children("%{id: 1, start: {MyServer, :start_link, 1}}") == []
    end

    test "Erlang module that doesn't exist, in a child spec" do
      assert children("%{id: 1, start: {:my_server, :start_link, [x]}}") == [
               {:my_server, :start_link, 1}
             ]

      assert children("%{id: 1, start: {:my_server, :start_link, args}}") == []
    end

    # The function is exported with 3 to 5 args.
    test "Erlang module that exists, in a child spec" do
      for {args, arities} <- [
            {"[]", [0, 3, 4, 5]},
            {"[x]", [1, 3, 4, 5]},
            {"[x, y, z]", 3..5},
            {"[x, y, z, v, w]", [5]},
            {"[x, y, z, v, w, u]", [6]},
            {"args", 3..5},
            {"[x | args]", 3..5},
            {"[x, y, z, v | args]", 4..5}
          ] do
        assert {args, children("%{id: 1, start: {:proc_lib, :start_link, #{args}}}")} ==
                 {args, mfas(:proc_lib, :start_link, arities)}
      end
    end

    test "map update" do
      assert children("%{spec | start: {MyServer, :start_link, [x]}}") ==
               mfas(MyServer, :start_link, 1..8)
    end

    test "overrides of Supervisor.child_spec/2" do
      assert children(
               "Supervisor.child_spec(MyServer, id: 1, start: {MyServer, :start_link, [x, y]})"
             ) == [otp_vertex(MyServer) | mfas(MyServer, :start_link, 2..8)]
    end

    test "6-tuple" do
      for restart <- [:permanent, :temporary, :transient] do
        code = "{1, {MyServer, :start_link, [x]}, #{inspect(restart)}, 5000, :worker, :dynamic}"

        assert children(code) == mfas(MyServer, :start_link, 1..8)
      end
    end

    test "Erlang module in a 6-tuple" do
      assert children("{1, {:proc_lib, :start_link, [x]}, :permanent, 5_000, :worker, []}") ==
               mfas(:proc_lib, :start_link, [1, 3, 4, 5])

      assert children("{1, {:my_server, :start_link, [x]}, :permanent, 5_000, :worker, []}") ==
               [{:my_server, :start_link, 1}]
    end

    test "module, function or whole start not written out" do
      assert children("%{id: 1, start: {MyServer, fun, [x]}}") == []
      assert children("%{id: 1, start: {module, :start_link, [x]}}") == []
      assert children("%{id: 1, start: start}") == []
    end

    test "that runs the function its args name" do
      for {start, expected} <- [
            {"{Agent, :start_link, [:my_agent, :init, [x]]}",
             Enum.sort([{:my_agent, :init, 1} | mfas(Agent, :start_link, 3..8)])},
            {"{Agent, :update, [x, :my_agent, :change, [y]]}",
             Enum.sort([{:my_agent, :change, 2} | mfas(Agent, :update, 4..8)])},
            {"{Task, :start_link, [:my_task, :run, []]}",
             Enum.sort([{:my_task, :run, 0} | mfas(Task, :start_link, 3..8)])},
            {"{:proc_lib, :start_link, [:my_server, :init, [x, y], 5_000]}",
             [{:my_server, :init, 2} | mfas(:proc_lib, :start_link, 4..5)]},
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
             [
               {:erlang, :apply, 3},
               {:my_server, :init, 1}
               | mfas(:proc_lib, :start_link, 3..5)
             ]},
            {"{:erlang, :apply, [:proc_lib, :start_link, [:my_server, :init, [x]]]}",
             [
               {:erlang, :apply, 3},
               {:my_server, :init, 1}
               | mfas(:proc_lib, :start_link, [3])
             ]},
            {"{:proc_lib, :start_link, [:timer, :tc, [:erlang, :apply, [:my_server, :init, [x]]]]}",
             [
               {:erlang, :apply, 3},
               {:my_server, :init, 1},
               {:proc_lib, :start_link, 3},
               {:proc_lib, :start_link, 4},
               {:proc_lib, :start_link, 5},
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

      assert children("%{id: 1, start: #{start}}") ==
               [otp_vertex(Agent) | mfas(Agent, :update, 4..8)] ++ [{:my_agent, :change, 2}]
    end

    test "whose args don't name the function to run" do
      for args <- [
            "[module, :run, [x]]",
            "[:my_task, fun, [x]]",
            "[:my_task, :run, args]",
            "[:my_task, :run, [x | args]]"
          ] do
        assert children("%{id: 1, start: {:proc_lib, :start_link, #{args}}}") ==
                 mfas(:proc_lib, :start_link, 3..5)
      end
    end

    test "call that runs the function its args name" do
      assert children("Task.start_link(:my_task, :run, [x])") == []
    end

    test "outside the place of one in a child spec" do
      for code <- start_places() do
        assert {code, start_functions(code)} == {code, mfas(MyServer, :start_link, 1..8)}
      end
    end

    test "each name that starts with start, outside the place of one in a child spec" do
      for function <- [:start, :start_link, :start_monitor],
          start = "MyServer, #{inspect(function)}, [x]",
          code <- ["{#{start}}", "child(#{start})", "MyModule.child(#{start})"] do
        assert {code, start_functions(code)} == {code, mfas(MyServer, function, 1..8)}
      end
    end

    test "name that doesn't start with start, only in the place of one in a child spec" do
      start = "{MyServer, :run, [x]}"

      for code <- [
            "%{id: 1, start: #{start}}",
            "%{spec | start: #{start}}",
            "[id: 1, start: #{start}]",
            "{1, #{start}, :permanent, 5_000, :worker, []}"
          ] do
        assert {code, children(code)} == {code, mfas(MyServer, :run, 1..8)}
      end

      assert children(start) == []
    end

    test "Erlang module outside the place of one in a child spec" do
      for code <- [
            "{:supervisor, :start_child, [x, y]}",
            "child(:supervisor, :start_child, [x, y])",
            "MyModule.child(:supervisor, :start_child, [x, y])"
          ] do
        assert {code, children(code)} == {code, [{:supervisor, :start_child, 2}]}
      end
    end

    test "Erlang module that exports the function with more args, outside the place of one in a child spec" do
      for args <- ["[x]", "args", "[x | args]"],
          start = ":supervisor, :start_child, #{args}",
          code <- ["{#{start}}", "child(#{start})"] do
        assert {code, children(code)} == {code, [{:supervisor, :start_child, 2}]}
      end
    end

    test "args that aren't written out, outside the place of one in a child spec" do
      for {args, arities} <- [{"args", 0..8}, {"[x | args]", 1..8}],
          code <- ["{MyServer, :start_link, #{args}}", "child(MyServer, :start_link, #{args})"] do
        assert {code, start_functions(code)} == {code, mfas(MyServer, :start_link, arities)}
      end
    end

    # The function runs only on the server with 3 args.
    test "page's or component's server handler, only with as many written args as it takes" do
      for function <- [:init, :command],
          {args, arities} <- [
            {"[]", [0, 1, 2, 4, 5, 6, 7, 8]},
            {"[x, y]", [2, 4, 5, 6, 7, 8]},
            {"[x, y, z]", 3..8},
            {"args", [0, 1, 2, 4, 5, 6, 7, 8]},
            {"[x, y, z | args]", 4..8}
          ],
          code = "%{id: 1, start: {MyPage, #{inspect(function)}, #{args}}}" do
        assert {code, start_functions(code)} == {code, mfas(MyPage, function, arities)}
      end
    end

    test "function that reads the database on the server, only with as many written args as it takes" do
      for {args, arities} <- [
            {"[]", [0, 4, 5, 6, 7, 8]},
            {"[x, y]", [2, 4, 5, 6, 7, 8]},
            {"args", [0, 4, 5, 6, 7, 8]}
          ],
          code = "%{id: 1, start: {Hologram.DB, :sql, #{args}}}" do
        assert {code, start_functions(code)} == {code, mfas(Hologram.DB, :sql, arities)}
      end
    end

    test "keyword list and empty list as the args of a call" do
      assert start_functions("child(MyServer, :start_link, trust: true)") ==
               mfas(MyServer, :start_link, 1..8)

      assert children("MyModule.child(MyServer, :start_link, [])") ==
               mfas(MyServer, :start_link, 0..8)

      assert children("fun.(MyServer, :start_link, [])") == mfas(MyServer, :start_link, 0..8)
    end

    test "that runs the function its args name, outside the place of one in a child spec" do
      expected = Enum.sort([{:my_task, :run, 1} | mfas(Task, :start_link, 3..8)])

      assert children("start = {Task, :start_link, [:my_task, :run, [x]]}") == expected

      assert start_functions("child(Task, :start_link, [:my_task, :run, [x]])") == expected
    end

    test "tuple written in the args of a call that runs it" do
      assert children("Registry.dispatch(x, y, {MyModule, :run, [[MyServer]]})") ==
               [otp_vertex(MyServer)]

      assert children(":rpc.pmap({MyServer, :run}, [x], y)") == []
    end

    test "that only looks like one" do
      for code <- lookalikes() do
        assert {code, start_functions(code)} == {code, []}
      end
    end
  end

  describe "list/1, modules that servers are started with" do
    test "each function that takes a callback module" do
      for {{module, function, arity} = mfa, {index, kind}} <-
            OtpBehaviours.callback_module_functions() do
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
      assert children(":gen_server.start_link(MyServer, x, [])") == [server_vertex(MyServer)]

      assert children(":gen_statem.start_link({:local, :my_name}, MyServer, x, [])") ==
               [server_vertex(MyServer)]

      assert children(":gen_event.add_handler(x, MyHandler, y)") == [server_vertex(MyHandler)]
      assert children("GenServer.start_link(MyServer, x)") == [server_vertex(MyServer)]
    end

    test "special process that hands sys a system message" do
      assert children(":sys.handle_system_msg(x, y, z, :my_process, [], :my_state)") ==
               [otp_vertex(:my_process)]

      assert children(":sys.handle_system_msg(x, y, z, MyProcess, [], :my_state)") ==
               [server_vertex(MyProcess)]

      assert children(":sys.handle_system_msg(x, y, z, module, [], :my_state)") == []
    end

    # The handler with its id could be a child with its arg too.
    test "Elixir gen_event handler with an id" do
      assert children(":gen_event.add_handler(x, {MyHandler, 1}, y)") ==
               [otp_vertex(MyHandler), server_vertex(MyHandler)]
    end

    test "Elixir module that is only named" do
      assert children("GenServer.call(MyServer, x)") == []
      assert children("MyModule.start_link(MyServer, x, [])") == []
      assert children("[MyServer]") == [otp_vertex(MyServer)]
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
      expected = Enum.sort([otp_vertex(:my_server) | mfas(GenServer, :start_link, 2..8)])

      assert children("%{id: 1, start: {GenServer, :start_link, [:my_server, x]}}") == expected

      assert children(
               "{1, {GenServer, :start_link, [:my_server, x]}, :permanent, 5_000, :worker, []}"
             ) == expected

      assert children("%{id: 1, start: {GenServer, :start_link, [x, :my_arg]}}") ==
               mfas(GenServer, :start_link, 2..8)
    end

    test "start function outside the place of one in a child spec" do
      assert children("start = {:gen_server, :start_link, [:my_server, x, []]}") ==
               Enum.sort([otp_vertex(:my_server) | mfas(:gen_server, :start_link, 3..4)])

      assert children("MyModule.child(GenServer, :start_link, [:my_server, x])") ==
               Enum.sort([otp_vertex(:my_server) | mfas(GenServer, :start_link, 2..8)])
    end

    test "start function with fewer args than it takes, which a supervisor can add" do
      for {start, vertices} <- [
            {":gen_server, :start_link, [:my_server]", mfas(:gen_server, :start_link, 3..4)},
            {":gen_server, :start_link, [{:local, :my_name}, :my_server]",
             mfas(:gen_server, :start_link, 3..4)},
            {":supervisor, :start_link, [:my_server]", mfas(:supervisor, :start_link, 2..3)},
            {"GenServer, :start_link, [:my_server]", mfas(GenServer, :start_link, 1..8)}
          ],
          code <- ["{#{start}}", "MyModule.child(#{start})"] do
        assert {code, children(code)} ==
                 {code, Enum.sort([otp_vertex(:my_server) | vertices])}
      end

      assert otp_vertex(:my_server) in children(
               "%{id: 1, start: {:gen_server, :start_link, [:my_server]}}"
             )
    end

    test "start function with as many args as one that starts a server takes, whose other args could be a server" do
      assert children("start = {:gen_server, :start_link, [:my_server, :ok, []]}") ==
               Enum.sort([otp_vertex(:my_server) | mfas(:gen_server, :start_link, 3..4)])

      assert children("start = {:supervisor, :start_link, [x, :my_arg]}") ==
               mfas(:supervisor, :start_link, 2..3)
    end

    test "start function with fewer args than it takes, only with the first atom in a server's place" do
      starts = mfas(:gen_server, :start_link, 3..4)

      assert children("start = {:gen_server, :start_link, [:my_server, :ok]}") ==
               Enum.sort([otp_vertex(:my_server) | starts])

      assert children("start = {:gen_server, :start_link, [MyServer, :ok]}") ==
               Enum.sort([otp_vertex(MyServer), server_vertex(MyServer) | starts])
    end

    test "child in the argument of a start function" do
      assert children("GenServer.start_link(:my_server, [MyChild])") ==
               [otp_vertex(MyChild), otp_vertex(:my_server)]
    end
  end

  describe "list/1, tuples that switch a running server to another module" do
    test "each tuple" do
      for {tuple, {index, _kind}} <- OtpBehaviours.switch_tuples(), other <- ["1", "x"] do
        code = switch_tuple(tuple, index, ":my_server", other)

        for template <- ["TUPLE", "[TUPLE]", "[TUPLE | y]", "{:next_state, :s, y, [z, TUPLE]}"] do
          template_code = String.replace(template, "TUPLE", code)

          assert {template_code, children(template_code)} ==
                   {template_code, [otp_vertex(:my_server)]}
        end
      end
    end

    test "keyword list" do
      assert children("{:keep_state, x, [change_callback_module: :my_server]}") ==
               [otp_vertex(:my_server)]

      assert children("[push_callback_module: :my_server]") == [otp_vertex(:my_server)]
    end

    test "result of init/1" do
      assert children("{:ok, :s, x, {:push_callback_module, :my_server}}") ==
               [otp_vertex(:my_server)]

      assert children("{:ok, :s, x, [{:push_callback_module, :my_server}]}") ==
               [otp_vertex(:my_server)]
    end

    test "tuple in a map" do
      assert children("%{actions: {:push_callback_module, :my_server}}") ==
               [otp_vertex(:my_server)]
    end

    test "action given to :gen_statem.enter_loop/5" do
      assert children(
               ":gen_statem.enter_loop(:server_1, [], :s, x, [{:push_callback_module, :server_2}])"
             ) == [otp_vertex(:server_1), otp_vertex(:server_2)]
    end

    test "several in one result" do
      assert children(
               "{:next_state, :s, x, [change_callback_module: :server_1, push_callback_module: :server_2]}"
             ) == [otp_vertex(:server_1), otp_vertex(:server_2)]
    end

    test "handler with an id" do
      assert children("{:swap_handler, x, y, {:my_handler, 1}, []}") == [otp_vertex(:my_handler)]

      assert children("{:swap_handler, :reply, x, y, {:my_handler, z}, []}") ==
               [otp_vertex(:my_handler)]
    end

    test "tuple where only a module can be" do
      assert children("{:change_callback_module, {:my_server, 1}}") == []
      assert children("{:push_callback_module, {:my_server, 1}}") == []
    end

    test "tuple that is also shaped like a child spec" do
      assert children("{:swap_handler, reply, :permanent, x, :my_handler, []}") ==
               [otp_vertex(:my_handler)]
    end

    test "child spec with the id :swap_handler" do
      for type <- [":supervisor", ":worker"] do
        code = "{:swap_handler, {MyModule, :boot, x}, :permanent, 5_000, #{type}, []}"

        assert {code, children(code)} ==
                 {code, children(String.replace(code, ":swap_handler", ":my_id"))}

        assert {code, children(code)} != {code, []}
      end
    end

    test "child in another element" do
      assert children("{:swap_handler, x, y, :my_handler, [MyChild]}") ==
               [otp_vertex(MyChild), otp_vertex(:my_handler)]
    end

    test "Elixir module" do
      for {tuple, {index, _kind}} <- OtpBehaviours.switch_tuples() do
        code = switch_tuple(tuple, index, "MyServer", "x")
        assert {code, children(code)} == {code, [server_vertex(MyServer)]}
      end
    end

    test "module from a variable" do
      for {tuple, {index, _kind}} <- OtpBehaviours.switch_tuples() do
        code = switch_tuple(tuple, index, "x", ":my_server")
        assert {code, children(code)} == {code, []}
      end

      assert children("{:swap_handler, x, y, {z, :my_id}, []}") == []
    end

    test "tag in a tuple of another size" do
      assert children("{:change_callback_module}") == []
      assert children("{:change_callback_module, :my_server, x}") == []
      assert children("{:push_callback_module, :my_server, x}") == []
      assert children("{:swap_handler, x, y, :my_handler}") == []
      assert children("{:swap_handler, x, y, z, :my_handler, :my_handler, []}") == []
    end

    test "tag as a map key" do
      assert children("%{change_callback_module: :my_server}") == []
      assert children("%{x | push_callback_module: :my_server}") == []
    end

    test "data that isn't such a tuple" do
      assert children("{:next_state, :s, :my_server, :pop_callback_module}") == []
      assert children("{:pop_callback_module, :my_server}") == []
      assert children("[:change_callback_module, :my_server]") == []
      assert children("{x, :my_server}") == []
      assert children("{}") == []
    end

    test "patterns" do
      code = """
      case x do
        {:change_callback_module, :my_server} -> 1
        z -> {:push_callback_module, :my_server} = z
        z -> fn {:swap_handler, _a, _b, :my_handler, _c} -> z end
      end
      """

      assert children(code) == []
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
        MyServer -> 1
        y when y == MyServer -> 2
        z -> MyServer = z
        z -> fn MyServer -> z end
        z -> with MyServer <- z, do: z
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

    assert children("%{id: 1, start: {:rpc, :multicall, [nodes, MyServer, fun, [x]]}}") ==
             [otp_vertex(MyServer) | mfas(:rpc, :multicall, 4..5)]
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
                 {code, calls([{:start, "MyServer", ":start_link", "[x]", 0}])}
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
        assert {code, start_calls(code)} == {code, calls([{:start, module, function, args, 0}])}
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
                    {:start, ":proc_lib", ":start_link", runner_args, 0},
                    {:run, module, function, args, 0}
                  ])}
      end
    end

    test "start function that puts an arg in front of the args list of the function it runs" do
      assert start_calls("%{id: 1, start: {Agent, :update, [x, module, :change, [y]]}}") ==
               calls([
                 {:start, "Agent", ":update", "[x, module, :change, [y]]", 0},
                 {:run, "module", ":change", "[y]", 1}
               ])
    end

    test ":erlang.apply/3 as the start function" do
      args = "[module, :init, [x]]"

      assert start_calls("%{id: 1, start: {:erlang, :apply, #{args}}}") ==
               calls([
                 {:start, ":erlang", ":apply", args, 0},
                 {:run, "module", ":init", "[x]", 0}
               ])

      assert start_calls("%{id: 1, start: {:erlang, :apply, args}}") ==
               calls([{:start, ":erlang", ":apply", "args", 0}, :unknown])
    end

    test "start function that runs a function that runs the one its args name" do
      apply_args = "[module, :init, [x]]"
      tc_args = "[:erlang, :apply, #{apply_args}]"
      runner_args = "[:timer, :tc, #{tc_args}]"

      assert start_calls("%{id: 1, start: {:timer, :tc, #{tc_args}}}") ==
               calls([
                 {:start, ":timer", ":tc", tc_args, 0},
                 {:run, ":erlang", ":apply", apply_args, 0},
                 {:run, "module", ":init", "[x]", 0}
               ])

      assert start_calls("%{id: 1, start: {:proc_lib, :start_link, #{runner_args}}}") ==
               calls([
                 {:start, ":proc_lib", ":start_link", runner_args, 0},
                 {:run, ":timer", ":tc", tc_args, 0},
                 {:run, ":erlang", ":apply", apply_args, 0},
                 {:run, "module", ":init", "[x]", 0}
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
                    {:start, ":proc_lib", ":start_link", runner_args, 0},
                    {:run, module, function, args, 0},
                    :unknown
                  ])}
      end
    end

    test "start function that isn't written out and may run the function its args name" do
      for args <- ["args", "[:my_server | args]"] do
        assert start_calls("%{id: 1, start: {:proc_lib, :start_link, #{args}}}") ==
                 calls([{:start, ":proc_lib", ":start_link", args, 0}, :unknown])
      end

      assert start_calls("%{id: 1, start: {module, :start_link, [:my_server, :init, [x]]}}") ==
               calls([{:start, "module", ":start_link", "[:my_server, :init, [x]]", 0}, :unknown])

      assert start_calls("%{id: 1, start: {module, fun, args}}") ==
               calls([{:start, "module", "fun", "args", 0}, :unknown])

      assert start_calls("%{id: 1, start: {:proc_lib, fun, [:my_server, :init, [x]]}}") ==
               calls([{:start, ":proc_lib", "fun", "[:my_server, :init, [x]]", 0}, :unknown])

      assert start_calls("%{id: 1, start: {module, :start_link, [x]}}") ==
               calls([{:start, "module", ":start_link", "[x]", 0}])
    end

    test "start function with two forms, with the function it runs in a variable" do
      runner_args = "[nodes, MyServer, fun, [x]]"

      assert start_calls("%{id: 1, start: {:rpc, :multicall, #{runner_args}}}") ==
               calls([
                 {:start, ":rpc", ":multicall", runner_args, 0},
                 {:run, "nodes", "MyServer", "fun", 0},
                 {:run, "MyServer", "fun", "[x]", 0}
               ])
    end

    test "start function that takes the function it runs in a tuple, with the tuple in a variable" do
      runner_args = "[registry, key, target]"

      assert start_calls("%{id: 1, start: {Registry, :dispatch, #{runner_args}}}") ==
               calls([{:start, "Registry", ":dispatch", runner_args, 0}, :unknown])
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
                 {code, calls([{:start, "MyServer", ":start_link", "[x]", 0}])}
      end
    end

    test "outside the place of a start tuple in a child spec, with args that aren't written out" do
      for {module, function} <- [{"MyServer", ":start_link"}, {":supervisor", ":start_child"}],
          args <- ["args", "args(x)", "[x | args]"],
          code <- ["{#{module}, #{function}, #{args}}", "child(#{module}, #{function}, #{args})"] do
        assert {code, start_calls(code)} == {code, calls([{:start, module, function, args, 0}])}
      end
    end

    test "Erlang module that exports the function with more args" do
      for code <- ["{:supervisor, :start_child, [x]}", "child(:supervisor, :start_child, [x])"] do
        assert {code, start_calls(code)} ==
                 {code, calls([{:start, ":supervisor", ":start_child", "[x]", 0}])}
      end
    end

    test "name that doesn't start with start, only in the place of a start tuple in a child spec" do
      start = "{MyServer, :run, [x]}"

      for code <- ["%{id: 1, start: #{start}}", "{1, #{start}, :permanent, 5_000, :worker, []}"] do
        assert {code, start_calls(code)} ==
                 {code, calls([{:start, "MyServer", ":run", "[x]", 0}])}
      end

      assert start_calls(start) == []
    end

    test "start function that is an alias, in the place of a start tuple" do
      assert start_calls("%{id: 1, start: {A, B, [x]}}") == calls([{:start, "A", "B", "[x]", 0}])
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

    test "tuple that switches a gen_event to another handler, shaped like a child spec" do
      assert start_calls("{:swap_handler, reply, :permanent, x, :my_handler, []}") == []
    end

    test "child spec with the id :swap_handler" do
      code = "{:swap_handler, {MyModule, :boot, [x]}, :permanent, 5_000, :worker, []}"

      assert start_calls(code) == start_calls(String.replace(code, ":swap_handler", ":my_id"))
      assert start_calls(code) != []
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
                 {:start, "B", ":start_link", "[x]", 0},
                 {:start, "A", ":start_link", "[x]", 0},
                 {:start, "B", ":start_link", "[x]", 0}
               ])
    end
  end

  describe "server_only_arities/2" do
    test "function of an Elixir module" do
      assert server_only_arities_of("MyPage", ":init") == [3]
      assert server_only_arities_of("MyPage", ":command") == [3]
      assert server_only_arities_of("MyPage", ":start_link") == []
    end

    test "each function of CallGraph.server_only_mfas/0" do
      for {module, function, arity} <- CallGraph.server_only_mfas() do
        assert arity in server_only_arities_of(inspect(module), inspect(function))
      end
    end

    test "function of another module with the name of one in CallGraph.server_only_mfas/0" do
      assert server_only_arities_of("MyPage", ":sql") == []
      assert server_only_arities_of("module", ":sql") == []
    end

    test "module not written out" do
      assert server_only_arities_of("module", ":init") == [3]
      assert server_only_arities_of("module", ":start_link") == []
    end

    test "function not written out" do
      assert server_only_arities_of("MyPage", "fun") == []
    end

    test "Erlang module" do
      assert server_only_arities_of(":my_server", ":init") == []
    end
  end

  describe "start_arities/3" do
    test "args list written out" do
      assert arities("[]") == Enum.to_list(0..8)
      assert arities("[x, y]") == Enum.to_list(2..8)
      assert arities("[1, 2, 3, 4, 5, 6, 7, 8]") == [8]
    end

    test "more args than a start function has" do
      assert arities("[1, 2, 3, 4, 5, 6, 7, 8, 9]") == [9]
    end

    test "args list not written out" do
      assert arities("args") == Enum.to_list(0..8)
    end

    test "args list whose tail isn't written out" do
      assert arities("[x, y | args]") == Enum.to_list(2..8)
    end

    test "function that runs only on the server" do
      assert arities("MyPage", ":init", "[x, y]") == [2, 4, 5, 6, 7, 8]
      assert arities("MyPage", ":init", "[x, y, z]") == Enum.to_list(3..8)
      assert arities("MyPage", ":init", "args") == [0, 1, 2, 4, 5, 6, 7, 8]
      assert arities("MyPage", ":init", "[x, y, z | args]") == Enum.to_list(4..8)
    end
  end

  test "start_name?/1" do
    assert start_name?(:start)
    assert start_name?(:start_link)
    refute start_name?(:restart)
    refute start_name?(:run)
  end
end
