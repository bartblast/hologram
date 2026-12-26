defmodule Hologram.Compiler.DynamicCallGateTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.DynamicCallGate

  alias Hologram.Commons.PLT
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Compiler.Digraph
  alias Hologram.Compiler.IR
  alias Hologram.Reflection
  alias Hologram.Test.Fixtures.Compiler.DynamicCallGate.Module1
  alias Hologram.Test.Fixtures.Compiler.DynamicCallGate.Module3
  alias Hologram.Test.Fixtures.Compiler.DynamicCallGate.Module4
  alias Hologram.Test.Fixtures.Compiler.DynamicCallGate.Module5
  alias Hologram.Test.Fixtures.Compiler.DynamicCallGate.Module6

  @erlang_js_dir Path.join([Reflection.root_dir(), "assets", "js", "erlang"])

  @build {Module1, :build, 1}
  @site {:dynamic_call, @build, :__changeset__, 0, {:param, 0}}

  # The graph of Module1, its reach from the given entry function, and what the gate opens for it.
  defp open_from(function, arity, graph \\ module_1_graph()) do
    entry = {Module1, function, arity}
    reached_vertices = Digraph.reachable(graph, [entry])

    open_functions(graph, reached_vertices, [entry], gate())
  end

  # What the gate opens for the reach of the given entry function of Module3 or Module4, on its graph
  # built from its IR and on the one built from its BEAM file. Opts:
  #
  #   * :callee - a function the graphs get an edge to from the entry
  #   * :pausable_execution? - the gate's setting, by default the one the module's graphs are built with
  defp open_from_ir_and_beam(module \\ Module3, function, arity, opts \\ []) do
    entry = {module, function, arity}
    graphs = if module == Module3, do: module_3_graphs(), else: module_4_graphs()

    for {module_graph, beam_elixir_modules} <- graphs do
      graph =
        if callee = opts[:callee],
          do: Digraph.add_edge(module_graph, entry, callee),
          else: module_graph

      gate = %{
        gate()
        | beam_elixir_modules: beam_elixir_modules,
          pausable_execution?: Keyword.get(opts, :pausable_execution?, module == Module4)
      }

      open_functions(graph, Digraph.reachable(graph, [entry]), [entry], gate)
    end
  end

  defp gate(runtime_open \\ []) do
    %{
      beam_elixir_modules: MapSet.new(),
      held_types: MapSet.new(),
      ir_plt: PLT.start(),
      pausable_execution?: false,
      runtime: %{
        exposed: %{},
        indirect_calls: [],
        open: MapSet.new(runtime_open),
        page_callers: %{}
      }
    }
  end

  # The graph of the given module built from its IR and the one built from its BEAM file, each with the
  # modules it holds from their BEAM files. Both hold the callee modules too, built from their IR, and
  # know the given module infos.
  defp ir_and_beam_graphs(module, callee_modules, pausable_execution?, module_infos \\ []) do
    beam_opts = [
      beam_elixir_modules: MapSet.new([module]),
      erlang_info_plt: PLT.start(),
      erlang_js_dir: @erlang_js_dir
    ]

    [ir_call_graph, beam_call_graph] =
      for opts <- [[], beam_opts] do
        start_opts = [{:module_info_plt, PLT.start(items: module_infos)} | opts]

        call_graph = %{
          CallGraph.start(start_opts)
          | pausable_execution?: pausable_execution?
        }

        Enum.each(callee_modules, &CallGraph.build(call_graph, IR.for_module(&1)))

        call_graph
      end

    module_def = IR.for_module(module)
    info = CompiledErlang.info(module, @erlang_js_dir)

    CallGraph.build(ir_call_graph, module_def)
    CallGraph.build_beam_module(beam_call_graph, module, info, module_def)

    [
      {CallGraph.get_graph(ir_call_graph), MapSet.new()},
      {CallGraph.get_graph(beam_call_graph), MapSet.new([module])}
    ]
  end

  defp module_1_graph do
    CallGraph.start()
    |> CallGraph.build(IR.for_module(Module1))
    |> CallGraph.get_graph()
  end

  # Both graphs of Module3 hold Module1 too, built from its IR.
  defp module_3_graphs, do: ir_and_beam_graphs(Module3, [Module1], false)

  # Both graphs of Module4 hold Module5 and Module6 too, built from their IR, and are built with
  # pausable execution on, since only then child specs count. The OTP vertex of Module6 leads to its
  # child_spec/1 (see Hologram.Compiler.CallGraph.otp_vertex/1).
  defp module_4_graphs do
    ir_and_beam_graphs(Module4, [Module5, Module6], true, [{Module6, %{child_spec?: true}}])
  end

  # The graph of Module1 where the given caller's edge to build/1 goes through a gated call.
  defp module_1_graph_with_gated_call(caller) do
    graph = module_1_graph()
    gated_call = CallGraph.gated_call_vertex(:pretty_print, caller, @build)

    edges =
      for {from, to} <- Digraph.edges(graph), {from, to} != {caller, @build}, do: {from, to}

    Digraph.add_edges(Digraph.new(), [{caller, gated_call}, {gated_call, @build} | edges])
  end

  # What the gate opens for with_literal/0, which keeps the site of build/1 closed, when the given
  # function also makes an indirect call with the given target and argument kinds.
  defp open_with_indirect_call(target, arg_kinds, caller \\ {Module1, :with_literal, 0}) do
    graph =
      Digraph.add_edge(module_1_graph(), caller, {:indirect_call, caller, target, arg_kinds})

    open_from(:with_literal, 0, graph)
  end

  # What the gate opens on a pages graph, which has the runtime's MFAs taken out, for code reached
  # from the given entry function, when Module1.build/1 is a runtime function whose dynamic call its
  # runtime callers keep closed and every other function of Module1 is page code. The runtime makes the
  # given indirect calls.
  defp open_on_pages_from(function, arity, runtime_indirect_calls \\ []) do
    full_graph = module_1_graph()
    graph = Digraph.remove_vertices(full_graph, [@build, @site])
    entry = {Module1, function, arity}

    page_callers =
      for {caller, _build} <- Digraph.incoming_edges(full_graph, @build), do: caller

    runtime = %{
      exposed: %{{@build, 0} => MapSet.new([{:__changeset__, 0}])},
      indirect_calls: runtime_indirect_calls,
      open: MapSet.new(),
      page_callers: %{@build => page_callers}
    }

    open_functions(graph, Digraph.reachable(graph, [entry]), [entry], %{gate() | runtime: runtime})
  end

  describe "open_functions/4" do
    test "no gate opens every reflection function" do
      assert open_functions(Digraph.new(), [], [], nil) ==
               MapSet.new([
                 {:__changeset__, 0},
                 {:__schema__, 1},
                 {:__schema__, 2}
               ])
    end

    test "nothing reached and nothing open in the runtime" do
      assert open_functions(Digraph.new(), [], [], gate()) == MapSet.new()
    end

    test "sites on modules that are not their function's parameter open the functions they call" do
      reached_vertices = [
        {:module_1, :fun_a, 1},
        {:dynamic_call, {:module_1, :fun_a, 1}, :__changeset__, 0, :open},
        {:dynamic_call, {:module_2, :fun_b, 2}, :__schema__, 2, :open},
        {:dynamic_call, {:module_3, :fun_c, 0}, :__schema__, 2, :open}
      ]

      assert open_functions(Digraph.new(), reached_vertices, [], gate()) ==
               MapSet.new([{:__changeset__, 0}, {:__schema__, 2}])
    end

    test "other vertices open nothing" do
      reached_vertices = [:module_1, {:module_1, :__struct__, 0}, {:module_2, :__changeset__, 0}]

      assert open_functions(Digraph.new(), reached_vertices, [], gate()) == MapSet.new()
    end

    test "the runtime's open functions are added" do
      reached_vertices = [{:dynamic_call, {:module_1, :fun_a, 1}, :__schema__, 1, :open}]

      assert open_functions(Digraph.new(), reached_vertices, [], gate([{:__changeset__, 0}])) ==
               MapSet.new([{:__schema__, 1}, {:__changeset__, 0}])
    end

    test "a caller passing a module written in the code keeps a site on a parameter closed" do
      assert open_from(:with_literal, 0) == MapSet.new()
    end

    test "a caller passing a value from state opens a site on a parameter" do
      assert open_from(:with_state_value, 1) == MapSet.new([{:__changeset__, 0}])
    end

    test "a caller passing its own parameter is followed to its callers" do
      assert open_from(:forwarding_with_literal, 0) == MapSet.new()
      assert open_from(:forwarding_with_state_value, 1) == MapSet.new([{:__changeset__, 0}])
    end

    test "a parameter passed through Agent.get/4 is followed at its index after the state" do
      assert open_from(:in_agent_with_literal, 0) == MapSet.new()
      assert open_from(:in_agent_with_state_value, 1) == MapSet.new([{:__changeset__, 0}])
    end

    test "a recursive chain is followed to an end" do
      assert open_from(:recursive_with_literal, 0) == MapSet.new()
    end

    test "a capture of the function opens a site on its parameter" do
      assert open_from(:capturing, 0) == MapSet.new([{:__changeset__, 0}])
    end

    test "a Function.capture/3 of the function next to a call with a written module opens a site on its parameter" do
      assert open_from(:capturing_by_name, 0) == MapSet.new([{:__changeset__, 0}])
    end

    test "an entry opens a site on its parameter" do
      assert open_from(:build, 1) == MapSet.new([{:__changeset__, 0}])
    end

    test "a function no reached function calls opens a site on its parameter" do
      assert open_functions(module_1_graph(), [@build, @site], [], gate()) ==
               MapSet.new([{:__changeset__, 0}])
    end

    test "a module vertex among the callers opens a site on a parameter" do
      graph = Digraph.add_edge(module_1_graph(), Module1, @build)
      reached_vertices = [Module1, @build, @site]

      assert open_functions(graph, reached_vertices, [Module1], gate()) ==
               MapSet.new([{:__changeset__, 0}])
    end

    test "a caller whose code shows no call of the function opens a site on a parameter" do
      graph = Digraph.add_edge(module_1_graph(), {Module1, :no_call, 0}, @build)

      assert open_from(:no_call, 0, graph) == MapSet.new([{:__changeset__, 0}])
    end

    test "the function that makes a gated call is followed like any caller" do
      literal_graph = module_1_graph_with_gated_call({Module1, :with_literal, 0})
      state_value_graph = module_1_graph_with_gated_call({Module1, :with_state_value, 1})

      assert open_from(:with_literal, 0, literal_graph) == MapSet.new()

      assert open_from(:with_state_value, 1, state_value_graph) ==
               MapSet.new([{:__changeset__, 0}])
    end

    test "a gated call opens a site another caller keeps closed" do
      caller = {Module1, :with_state_value, 1}
      entries = [caller, {Module1, :with_literal, 0}]

      # The gated call is not among the reached vertices when the walk that listed them left it out.
      graph = module_1_graph_with_gated_call(caller)
      reached_vertices = entries ++ [@build, @site]

      assert open_functions(graph, reached_vertices, entries, gate()) ==
               MapSet.new([{:__changeset__, 0}])
    end

    test "puts the IR of a module it reads into the gate's IR PLT" do
      %{ir_plt: ir_plt} = gate = gate()
      graph = module_1_graph()
      entry = {Module1, :with_literal, 0}

      open_functions(graph, Digraph.reachable(graph, [entry]), [entry], gate)

      assert PLT.member?(ir_plt, Module1)
    end

    test "a reached page caller passing a value from state opens an exposed runtime call" do
      assert open_on_pages_from(:with_state_value, 1) == MapSet.new([{:__changeset__, 0}])
    end

    test "a reached page caller passing a written module keeps an exposed runtime call closed" do
      assert open_on_pages_from(:with_literal, 0) == MapSet.new()
    end

    test "a reached page caller passing its own parameter is followed to its page callers" do
      assert open_on_pages_from(:forwarding_with_literal, 0) == MapSet.new()

      assert open_on_pages_from(:forwarding_with_state_value, 1) ==
               MapSet.new([{:__changeset__, 0}])
    end

    test "a page caller outside the reach leaves an exposed runtime call closed" do
      assert open_on_pages_from(:no_call, 0) == MapSet.new()
    end

    test "an indirect call passing a value from state opens a site a named caller keeps closed" do
      assert open_from(:indirect_with_state_value, 2) == MapSet.new([{:__changeset__, 0}])
    end

    test "an indirect call passing a written module keeps a site closed" do
      assert open_from(:indirect_with_literal, 1) == MapSet.new()
    end

    test "an indirect call passing its function's parameter is followed to that function's callers" do
      assert open_from(:indirect_with_param_from_literal, 1) == MapSet.new()

      assert open_from(:indirect_with_param_from_state_value, 2) ==
               MapSet.new([{:__changeset__, 0}])
    end

    test "an indirect call whose argument list is not written out opens a site" do
      assert open_from(:indirect_with_unknown_args, 2) == MapSet.new([{:__changeset__, 0}])
    end

    test "an indirect call of the function's module, name and arity opens a site" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_with_indirect_call({nil, :build, 1}, [:other]) == opened
      assert open_with_indirect_call({nil, :build, 1}, nil) == opened
      assert open_with_indirect_call({Module1, :build, 1}, nil) == opened
      assert open_with_indirect_call({Module1, :build, nil}, nil) == opened
    end

    test "an indirect call of another module, name or arity keeps a site closed" do
      assert open_with_indirect_call({Module3, :build, 1}, nil) == MapSet.new()
      assert open_with_indirect_call({Module3, :build, nil}, nil) == MapSet.new()
      assert open_with_indirect_call({nil, :forwarding, 1}, [:other]) == MapSet.new()
      assert open_with_indirect_call({nil, :build, 2}, [:other, :other]) == MapSet.new()
    end

    test "an indirect call that isn't reached keeps a site closed" do
      assert open_with_indirect_call({nil, :build, 1}, [:other], {Module1, :no_call, 0}) ==
               MapSet.new()
    end

    test "only the argument at the parameter's index decides for an indirect call" do
      caller = {Module1, :recursive_with_literal, 0}

      for {arg_kinds, opened} <- [
            {[:literal, :other], []},
            {[:other, :literal], [{:__changeset__, 0}]}
          ] do
        indirect_call = {:indirect_call, caller, {nil, :recursive, 2}, arg_kinds}
        graph = Digraph.add_edge(module_1_graph(), caller, indirect_call)

        assert open_from(:recursive_with_literal, 0, graph) == MapSet.new(opened)
      end
    end

    test "a function that calls itself indirectly ends the walk" do
      assert open_from(:recursive_indirectly_with_literal, 1) == MapSet.new()
    end

    test "a page's indirect call opens an exposed runtime call no reached page caller makes" do
      assert open_on_pages_from(:calling_indirectly_with_state_value, 2) ==
               MapSet.new([{:__changeset__, 0}])
    end

    test "a page's indirect call passing a written module keeps an exposed runtime call closed" do
      assert open_on_pages_from(:calling_indirectly_with_literal, 1) == MapSet.new()
    end

    test "a runtime's indirect call opens a site in a page's function" do
      gate = put_in(gate().runtime.indirect_calls, [{{nil, :build, 1}, [:other]}])
      graph = module_1_graph()
      entry = {Module1, :with_literal, 0}

      assert open_functions(graph, Digraph.reachable(graph, [entry]), [entry], gate) ==
               MapSet.new([{:__changeset__, 0}])
    end

    test "a runtime's indirect call leaves an exposed runtime call closed" do
      assert open_on_pages_from(:with_literal, 0, [{{nil, :build, 1}, [:other]}]) == MapSet.new()
    end
  end

  describe "open_functions/4, a module built from its BEAM file" do
    test "erlc inlines the fixture's functions" do
      [_ir_graph, {graph, _beam_elixir_modules}] = module_3_graphs()
      inlined = {Module3, :inlined, 1}

      refute Digraph.has_edge?(graph, {Module3, :calling_inlined_with_param, 1}, inlined)
      refute Digraph.has_edge?(graph, {Module3, :inlined_calling_inlined, 1}, inlined)

      refute Digraph.has_edge?(
               graph,
               {Module3, :through_two_inlined, 1},
               {Module3, :inlined_calling_inlined, 1}
             )

      refute Digraph.has_edge?(
               graph,
               {Module3, :through_inlined_calling_build, 1},
               {Module3, :inlined_calling_build, 1}
             )

      refute Digraph.has_edge?(
               graph,
               {Module3, :through_inlined_calling_build_remotely, 1},
               {Module3, :inlined_calling_build_remotely, 1}
             )

      refute Digraph.has_edge?(
               graph,
               {Module3, :through_inlined_calling_indirectly, 2},
               {Module3, :inlined_calling_indirectly, 2}
             )
    end

    test "a caller the function was inlined into, passing a value from state, opens" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(:through_inlined, 1) == [opened, opened]
    end

    test "a caller inlined away itself is followed to the caller it was inlined into" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(:through_two_inlined, 1) == [opened, opened]
    end

    test "a caller inlined away that keeps its own edge to the function is followed too" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(:through_inlined_calling_build, 1) == [opened, opened]
    end

    test "a call of another module's function in a caller inlined away is followed too" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(:through_inlined_calling_build_remotely, 1) == [opened, opened]
    end

    test "a page caller inlined away opens an exposed runtime call" do
      build = {Module3, :build, 1}
      site = {:dynamic_call, build, :__changeset__, 0, {:param, 0}}
      entry = {Module3, :through_inlined_calling_build, 1}

      for {full_graph, beam_elixir_modules} <- module_3_graphs() do
        page_callers =
          for {caller, _build} <- Digraph.incoming_edges(full_graph, build), do: caller

        graph = Digraph.remove_vertices(full_graph, [build, site])

        runtime = %{
          exposed: %{{build, 0} => MapSet.new([{:__changeset__, 0}])},
          indirect_calls: [],
          open: MapSet.new(),
          page_callers: %{build => page_callers}
        }

        gate = %{gate() | beam_elixir_modules: beam_elixir_modules, runtime: runtime}

        assert open_functions(graph, Digraph.reachable(graph, [entry]), [entry], gate) ==
                 MapSet.new([{:__changeset__, 0}])
      end
    end

    test "an indirect call in a function inlined away is followed to the caller it's inlined into" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(:through_inlined_calling_indirectly, 2) == [opened, opened]

      assert open_from_ir_and_beam(:through_inlined_calling_indirectly_with_literal, 1) ==
               [MapSet.new(), MapSet.new()]
    end

    test "a spawn on a module the code doesn't name is followed like any indirect call" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(:spawning_indirectly_with_state_value, 2) == [opened, opened]

      assert open_from_ir_and_beam(:spawning_indirectly_with_literal, 1) ==
               [MapSet.new(), MapSet.new()]
    end

    test "a function run by another one on a module the code doesn't name is followed too" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(:through_spawning_runner_indirectly, 2) == [opened, opened]
      assert open_from_ir_and_beam(:spawning_runner_of_reflection_function, 1) == [opened, opened]
    end

    test "a call whose function name is in a variable, passing a value from state, opens" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(:unknown_function_applied, 1) == [opened, opened]
      assert open_from_ir_and_beam(:unknown_function_spawned, 1) == [opened, opened]
      assert open_from_ir_and_beam(:unknown_function_from_pattern, 2) == [opened, opened]
    end

    test "a capture whose function name is in a variable opens" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(:unknown_function_captured, 0) == [opened, opened]
    end

    test "a call whose function name is in a variable, passing a written module, keeps a site closed" do
      assert open_from_ir_and_beam(:unknown_function_applied_with_literal, 0) ==
               [MapSet.new(), MapSet.new()]
    end

    # The graph built from the IR has no edge to a function named in a variable, so it doesn't reach it.
    test "a call that only might run the function doesn't keep a site closed on its own" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(:unknown_function_alone, 0) == [MapSet.new(), opened]

      assert open_from_ir_and_beam(:unknown_target_and_unrelated_call, 3) == [
               MapSet.new(),
               opened
             ]
    end

    test "a call whose whole target is in a variable opens" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(:unknown_target_dispatched, 1) == [opened, opened]
      assert open_from_ir_and_beam(:unknown_target_evaluated, 1) == [opened, opened]
      assert open_from_ir_and_beam(:unknown_target_mapped, 1) == [opened, opened]
    end

    test "a function written on the spot in place of a target keeps a site closed" do
      assert open_from_ir_and_beam(:written_function_dispatched, 1) ==
               [MapSet.new(), MapSet.new()]
    end

    test "a spawn function that is itself called indirectly, passing a value from state, opens" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(:runner_applied, 1) == [opened, opened]
      assert open_from_ir_and_beam(:runner_in_variable, 1) == [opened, opened]
      assert open_from_ir_and_beam(:runner_name_in_variable, 1) == [opened, opened]
      assert open_from_ir_and_beam(:runner_spawned, 1) == [opened, opened]
    end

    test "a spawn function called with apply/3, passing a written module, keeps a site closed" do
      closed = [MapSet.new(), MapSet.new()]

      assert open_from_ir_and_beam(:runner_applied_with_literal, 0) == closed
      assert open_from_ir_and_beam(:runner_applied_with_literal_alone, 0) == closed
    end

    test "a spawn function run by another one is followed to the args it's named with" do
      opened = MapSet.new([{:__changeset__, 0}])
      closed = MapSet.new()

      assert open_from_ir_and_beam(:runner_spawned_alone, 1) == [opened, opened]
      assert open_from_ir_and_beam(:runner_spawned_with_literal_alone, 0) == [closed, closed]
    end

    # The graph built from the IR has no edge to the function, so it doesn't reach it.
    test "a spawn function on a module in a variable doesn't keep a site closed on its own" do
      assert open_from_ir_and_beam(:runner_in_variable_alone, 0) ==
               [MapSet.new(), MapSet.new([{:__changeset__, 0}])]
    end

    test "a function that a task or an agent runs is followed to the args it's named with" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(:in_task_with_state_value, 1) == [opened, opened]
      assert open_from_ir_and_beam(:in_task_with_literal, 0) == [MapSet.new(), MapSet.new()]

      assert open_from_ir_and_beam(:in_agent_with_state_value, 2) == [opened, opened]
      assert open_from_ir_and_beam(:in_agent_with_literal, 1) == [MapSet.new(), MapSet.new()]
    end

    test "a site on the state an agent gives the function it runs opens" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(:in_agent_with_unknown_state, 1) == [opened, opened]
    end

    test "a function that only a task calls is reached and followed" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(:in_only_task_with_state_value, 1) == [opened, opened]
      assert open_from_ir_and_beam(:in_only_task_with_literal, 0) == [MapSet.new(), MapSet.new()]
    end

    test "a hibernate/3 on a named module is followed through the edge to its function" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(:hibernating_with_state_value, 1) == [opened, opened]
      assert open_from_ir_and_beam(:hibernating_with_literal, 0) == [MapSet.new(), MapSet.new()]
    end

    test "a caller that isn't reached, nor inlined into a reached function, opens nothing" do
      assert open_from_ir_and_beam(:without_inlined_caller, 0) == [MapSet.new(), MapSet.new()]
    end

    test "an anonymous function passing a written module keeps a site closed" do
      assert open_from_ir_and_beam(:in_lambda_with_literal, 1) == [MapSet.new(), MapSet.new()]
    end

    test "a comprehension passing a written module keeps a site closed" do
      assert open_from_ir_and_beam(:in_comprehension_with_literal, 1) ==
               [MapSet.new(), MapSet.new()]
    end

    test "an anonymous function passing its enclosing function's parameter is followed" do
      assert open_from_ir_and_beam(:in_lambda_with_param_from_literal, 1) ==
               [MapSet.new(), MapSet.new()]
    end

    test "an anonymous function passing anything else opens" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(:in_lambda_with_state_value, 1) == [opened, opened]
    end
  end

  describe "open_functions/4, child specs, with pausable execution on" do
    test "a child spec on a module the code doesn't name opens" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(Module4, :unknown_module, 2) == [opened, opened]
    end

    test "a child spec with an argument list that isn't written out opens" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(Module4, :unknown_args, 1) == [opened, opened]
    end

    test "a child spec passing a written module keeps a site closed" do
      assert open_from_ir_and_beam(Module4, :unknown_module_with_literal, 1) ==
               [MapSet.new(), MapSet.new()]
    end

    test "a child spec with fewer args than the function called directly takes opens, since a supervisor can add args" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(Module4, :fewer_args_direct_call, 0) ==
               [MapSet.new(), MapSet.new()]

      assert open_from_ir_and_beam(Module4, :fewer_args, 0) == [opened, opened]
      assert open_from_ir_and_beam(Module4, :fewer_args_on_unknown_module, 1) == [opened, opened]
    end

    test "a start of a server handler counts only with as many written args as it takes, as in the graph" do
      opened = MapSet.new([{:__changeset__, 0}])
      closed = MapSet.new()

      for {function, arity} <- [
            {:server_handler_with_fewer_args, 0},
            {:server_handler_with_unknown_args, 1},
            {:server_handler_with_unknown_module, 2}
          ] do
        assert {function, open_from_ir_and_beam(Module4, function, arity)} ==
                 {function, [closed, closed]}
      end

      assert open_from_ir_and_beam(Module4, :server_handler_with_all_args, 1) == [opened, opened]
    end

    test "a function that a start function runs gets no added args" do
      assert open_from_ir_and_beam(Module4, :fewer_args_to_run, 0) ==
               [MapSet.new(), MapSet.new()]
    end

    test "a child spec passing its function's parameter is followed to that function's callers" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(Module4, :unknown_module_with_param_from_state_value, 2) ==
               [opened, opened]

      assert open_from_ir_and_beam(Module4, :unknown_module_with_param_from_literal, 1) ==
               [MapSet.new(), MapSet.new()]
    end

    test "a child spec on a module the code doesn't name, in another function than the direct call, is followed" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(
               Module4,
               :direct_call_and_other_function_with_unknown_module,
               2
             ) == [opened, opened]

      assert open_from_ir_and_beam(
               Module4,
               :direct_call_and_other_function_with_unknown_module_and_literal,
               1
             ) == [MapSet.new(), MapSet.new()]
    end

    test "a child spec with an argument list that isn't written out, in another function than the direct call, opens" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(
               Module4,
               :direct_call_and_other_function_with_unknown_args,
               1
             ) == [opened, opened]
    end

    test "a child spec with everything written out counts as a call with its args" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(Module4, :child_with_literal, 0) ==
               [MapSet.new(), MapSet.new()]

      assert open_from_ir_and_beam(Module4, :child_with_state_value, 1) == [opened, opened]
    end

    test "a child spec next to a direct call with a written module is followed too" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(Module4, :direct_call, 0) == [MapSet.new(), MapSet.new()]

      assert open_from_ir_and_beam(Module4, :direct_call_and_child_with_state_value, 1) ==
               [opened, opened]
    end

    test "a start function that runs the function its args name is followed to that one's args" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(Module4, :run_child_with_state_value, 1) == [opened, opened]

      assert open_from_ir_and_beam(Module4, :run_child_with_literal, 0) ==
               [MapSet.new(), MapSet.new()]
    end

    test "a start function that runs another one with :erlang.apply/3 is followed to that one's args" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(Module4, :apply_child_with_state_value, 1) == [opened, opened]

      assert open_from_ir_and_beam(Module4, :apply_child_with_literal, 0) ==
               [MapSet.new(), MapSet.new()]
    end

    test "a function that a start function runs through another one is followed to its args" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(Module4, :nested_run_child_with_state_value, 1) ==
               [opened, opened]

      assert open_from_ir_and_beam(Module4, :nested_run_child_with_literal, 0) ==
               [MapSet.new(), MapSet.new()]
    end

    test "a child spec with everything written out, passing its function's parameter, is followed" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(Module4, :child_with_param_from_state_value, 1) ==
               [opened, opened]

      assert open_from_ir_and_beam(Module4, :child_with_param_from_literal, 0) ==
               [MapSet.new(), MapSet.new()]
    end

    test "a child spec in a function erlc inlined is followed to the caller it's inlined into" do
      [_ir_graph, {graph, _beam_elixir_modules}] = module_4_graphs()

      refute Digraph.has_edge?(
               graph,
               {Module4, :through_inlined_child_with_state_value, 1},
               {Module4, :inlined_child, 1}
             )

      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(Module4, :through_inlined_child_with_state_value, 1) ==
               [opened, opened]

      assert open_from_ir_and_beam(Module4, :through_inlined_child_with_literal, 0) ==
               [MapSet.new(), MapSet.new()]
    end

    test "a module and arg child of a worker with child_spec/1, next to a direct call, opens" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(Module4, :direct_call_and_module_child, 1) == [opened, opened]
    end

    test "a child spec whose start is in a variable, next to a direct call, opens" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(Module4, :direct_call_and_unknown_start, 1) == [opened, opened]
    end

    test "a start function written outside the place of one in a child spec is followed to its args" do
      opened = MapSet.new([{:__changeset__, 0}])

      for {with_state_value, with_literal} <- [
            {:start_in_6_tuple_with_state_value, :start_in_6_tuple_with_literal},
            {:start_in_map_put_with_state_value, :start_in_map_put_with_literal},
            {:start_parts_to_helper_with_state_value, :start_parts_to_helper_with_literal},
            {:start_parts_to_unknown_helper_with_state_value,
             :start_parts_to_unknown_helper_with_literal},
            {:start_to_helper_with_state_value, :start_to_helper_with_literal},
            {:start_under_unknown_key_with_state_value, :start_under_unknown_key_with_literal}
          ] do
        assert {with_state_value, open_from_ir_and_beam(Module4, with_state_value, 2)} ==
                 {with_state_value, [opened, opened]}

        assert {with_literal, open_from_ir_and_beam(Module4, with_literal, 1)} ==
                 {with_literal, [MapSet.new(), MapSet.new()]}
      end
    end

    test "a start function written outside the place of one in a child spec explains its edge" do
      [{ir_graph, _no_beam_modules}, {beam_graph, _beam_modules}] = module_4_graphs()
      caller = {Module4, :only_start_in_map_put_with_literal, 1}

      for graph <- [ir_graph, beam_graph] do
        assert Digraph.has_edge?(graph, caller, {Module5, :start_link, 1})
      end

      assert open_from_ir_and_beam(Module4, :only_start_in_map_put_with_literal, 1) ==
               [MapSet.new(), MapSet.new()]
    end

    test "a function whose name doesn't start with start is followed to its args only in a child spec" do
      opened = MapSet.new([{:__changeset__, 0}])
      closed = MapSet.new()

      assert open_from_ir_and_beam(Module4, :build_in_child_spec, 1) == [opened, opened]
      assert open_from_ir_and_beam(Module4, :build_in_tuple, 1) == [closed, closed]
      assert open_from_ir_and_beam(Module4, :build_parts_to_helper, 1) == [closed, closed]
    end

    test "a child spec whose start function only might run the one its args name opens" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(Module4, :direct_call_and_unknown_runner, 1) ==
               [opened, opened]
    end

    # The graph gets the edge of such a start from the bytecode, and only when pausable execution is on
    # for the whole app, so it's added here.
    test "a child spec that only might start the function doesn't keep a site closed on its own" do
      opened = MapSet.new([{:__changeset__, 0}])
      opts = [callee: {Module5, :start_link, 1}]

      assert open_from_ir_and_beam(Module4, :only_unknown_module_with_literal, 1, opts) ==
               [opened, opened]
    end

    test "with the setting off, a child spec doesn't explain a caller's edge" do
      opened = MapSet.new([{:__changeset__, 0}])

      assert open_from_ir_and_beam(Module4, :child_with_literal, 0, pausable_execution?: false) ==
               [opened, opened]
    end
  end

  describe "runtime_dynamic_calls/5" do
    test "a call the runtime's own callers keep closed is exposed, with its page callers" do
      result =
        runtime_dynamic_calls(
          module_1_graph(),
          [@build, {Module1, :with_literal, 0}],
          PLT.start(),
          MapSet.new(),
          false
        )

      assert result == %{
               exposed: %{{@build, 0} => MapSet.new([{:__changeset__, 0}])},
               indirect_calls: [],
               open: MapSet.new(),
               page_callers: %{
                 @build => [
                   {Module1, :capturing, 0},
                   {Module1, :capturing_by_name, 0},
                   {Module1, :forwarding, 1},
                   {Module1, :recursive, 2},
                   {Module1, :with_state_value, 1}
                 ]
               }
             }
    end

    test "a call a runtime caller opens is open" do
      result =
        runtime_dynamic_calls(
          module_1_graph(),
          [@build, {Module1, :with_state_value, 1}],
          PLT.start(),
          MapSet.new(),
          false
        )

      assert result.open == MapSet.new([{:__changeset__, 0}])
      assert result.exposed == %{}
    end

    test "a runtime function that makes a gated call is followed like any caller" do
      caller = {Module1, :with_state_value, 1}

      result =
        runtime_dynamic_calls(
          module_1_graph_with_gated_call(caller),
          [@build, {Module1, :with_literal, 0}, caller],
          PLT.start(),
          MapSet.new(),
          false
        )

      assert result.open == MapSet.new([{:__changeset__, 0}])
      assert result.exposed == %{}
    end

    test "the page caller in a gated call is the function that makes it" do
      result =
        runtime_dynamic_calls(
          module_1_graph_with_gated_call({Module1, :with_state_value, 1}),
          [@build, {Module1, :with_literal, 0}],
          PLT.start(),
          MapSet.new(),
          false
        )

      assert result.page_callers == %{
               @build => [
                 {Module1, :capturing, 0},
                 {Module1, :capturing_by_name, 0},
                 {Module1, :forwarding, 1},
                 {Module1, :recursive, 2},
                 {Module1, :with_state_value, 1}
               ]
             }
    end

    # The runtime's MFAs hold no module vertex, and the runtime calls a component's functions through
    # one, with arguments the walk cannot see.
    test "a module vertex among the callers opens a runtime call a runtime caller keeps closed" do
      graph = Digraph.add_edge(module_1_graph(), Module1, @build)

      result =
        runtime_dynamic_calls(
          graph,
          [@build, {Module1, :with_literal, 0}],
          PLT.start(),
          MapSet.new(),
          false
        )

      assert result.open == MapSet.new([{:__changeset__, 0}])
      assert result.exposed == %{}
    end

    test "every parameter a closed chain goes through is exposed" do
      runtime_mfas = [
        @build,
        {Module1, :forwarding, 1},
        {Module1, :forwarding_with_literal, 0}
      ]

      result =
        runtime_dynamic_calls(module_1_graph(), runtime_mfas, PLT.start(), MapSet.new(), false)

      assert result.open == MapSet.new()

      assert result.exposed == %{
               {@build, 0} => MapSet.new([{:__changeset__, 0}]),
               {{Module1, :forwarding, 1}, 0} => MapSet.new([{:__changeset__, 0}])
             }
    end

    test "an indirect call between runtime functions is followed to a written module" do
      runtime_mfas = [
        @build,
        {Module1, :calling_indirectly, 2},
        {Module1, :calling_indirectly_with_literal, 1},
        {Module1, :with_literal, 0}
      ]

      result =
        runtime_dynamic_calls(module_1_graph(), runtime_mfas, PLT.start(), MapSet.new(), false)

      assert result.open == MapSet.new()

      assert result.exposed == %{
               {@build, 0} => MapSet.new([{:__changeset__, 0}]),
               {{Module1, :calling_indirectly, 2}, 1} => MapSet.new([{:__changeset__, 0}])
             }
    end

    test "an indirect call between runtime functions is followed to a value from state" do
      runtime_mfas = [
        @build,
        {Module1, :calling_indirectly, 2},
        {Module1, :calling_indirectly_with_state_value, 2},
        {Module1, :with_literal, 0}
      ]

      result =
        runtime_dynamic_calls(module_1_graph(), runtime_mfas, PLT.start(), MapSet.new(), false)

      assert result.open == MapSet.new([{:__changeset__, 0}])
      assert result.exposed == %{}
    end

    test "returns the runtime's indirect calls, once and sorted, with parameters as other values" do
      # The indirect calls of the first two differ only in the kind of the argument.
      runtime_mfas = [
        {Module1, :indirect_with_state_value, 2},
        {Module1, :calling_indirectly, 2},
        {Module1, :recursive_indirectly, 3},
        {Module1, :indirect_with_unknown_args, 2}
      ]

      result =
        runtime_dynamic_calls(module_1_graph(), runtime_mfas, PLT.start(), MapSet.new(), false)

      assert result.indirect_calls == [
               {{nil, :build, 1}, [:other]},
               {{nil, :build, nil}, nil},
               {{nil, :recursive_indirectly, 3}, [:other, :other, :other]}
             ]
    end

    test "a runtime function inlined into its caller is resolved by what that caller passes" do
      inlined = {Module3, :inlined, 1}
      with_literal = {Module3, :calling_inlined_with_literal, 0}
      with_param = {Module3, :calling_inlined_with_param, 1}

      # through_inlined/1 calls with_param with a value from state.
      runtime_mfas = [inlined, with_literal, with_param, {Module3, :through_inlined, 1}]

      for {graph, beam_elixir_modules} <- module_3_graphs() do
        result =
          runtime_dynamic_calls(graph, runtime_mfas, PLT.start(), beam_elixir_modules, false)

        assert result.open == MapSet.new([{:__changeset__, 0}])
        assert result.exposed == %{}
      end
    end

    # The OTP vertex calls child_spec/1 with the arg of the child, but isn't one of the runtime's MFAs.
    test "a module and arg child of the runtime opens next to a written call of child_spec/1" do
      runtime_mfas = [
        {Module4, :child_spec_call, 0},
        {Module4, :module_child, 1},
        {Module6, :child_spec, 1},
        {Module6, :start_link, 1}
      ]

      for {graph, beam_elixir_modules} <- module_4_graphs() do
        result =
          runtime_dynamic_calls(graph, runtime_mfas, PLT.start(), beam_elixir_modules, true)

        assert result.open == MapSet.new([{:__changeset__, 0}])
      end
    end

    test "a child spec of a runtime function counts only with pausable execution on" do
      start_link = {Module5, :start_link, 1}
      runtime_mfas = [start_link, {Module4, :child_with_literal, 0}]

      for {graph, beam_elixir_modules} <- module_4_graphs(),
          {pausable_execution?, opened, exposed} <- [
            {true, [], %{{start_link, 0} => MapSet.new([{:__changeset__, 0}])}},
            {false, [{:__changeset__, 0}], %{}}
          ] do
        result =
          runtime_dynamic_calls(
            graph,
            runtime_mfas,
            PLT.start(),
            beam_elixir_modules,
            pausable_execution?
          )

        assert result.open == MapSet.new(opened)
        assert result.exposed == exposed
      end
    end
  end
end
