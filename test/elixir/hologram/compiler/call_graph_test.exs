# credo:disable-for-this-file Credo.Check.Design.DuplicatedCode
defmodule Hologram.Compiler.CallGraphTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.CallGraph

  alias Hologram.Commons.PLT
  alias Hologram.Commons.SerializationUtils
  alias Hologram.Commons.TaskUtils
  alias Hologram.Compiler
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Compiler.Context
  alias Hologram.Compiler.Digraph
  alias Hologram.Compiler.DynamicCallSites
  alias Hologram.Compiler.FixedOptions
  alias Hologram.Compiler.IR
  alias Hologram.Compiler.MFARunners
  alias Hologram.Component
  alias Hologram.Realtime
  alias Hologram.Reflection

  alias Hologram.Test.Fixtures.Compiler.Bytecode.Module1, as: BytecodeModule1
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module1
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module10
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module11
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module12
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module13
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module14
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module15
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module16
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module17
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module18
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module19
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module2
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module20
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module21
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module22
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module24
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module25
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module27
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module28
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module3
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module30
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module31
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module32
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module33
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module35
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module36
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module37
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module38
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module39
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module4
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module40
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module41
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module42
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module43
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module44
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module45
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module46
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module47
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module48
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module49
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module5
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module50
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module58
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module59
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module6
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module60
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module61
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module62
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module63
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module64
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module65
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module66
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module67
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module68
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module69
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module7
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module70
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module71
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module72
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module73
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module74
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module75
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module8
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module9
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Protocol1
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Struct1
  alias Hologram.Test.Fixtures.Component.Module36, as: ComponentModule36
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module12, as: InspectedEntity
  alias Hologram.Test.Fixtures.Policy.Readers.Module18, as: ReadersReport

  alias String.Chars.Hologram.Test.Fixtures.Compiler.CallGraph.Module12, as: StringCharsModule12

  # The calls of :io_lib.format/2 in reach_modules_with_format/2 (see reach_callee_ir/1): by its name
  # alone, with a format that can need the pretty printer, and with one that doesn't.
  @format_by_name {:by_name, :format, 2}
  @heavy_format {:io_lib, :format, 2}
  @light_format {:light_format, 2}

  # The functions of reach_modules_with_format/2 that lead to the pretty printer.
  @format_mfas [{:io_lib, :format, 2}, {:io_lib_format, :print, 12}]

  @pretty_print {:io_lib_pretty, :print, 2}

  @erlang_js_dir Path.join([Reflection.root_dir(), "assets", "js", "erlang"])

  # The client runtime files that define the manually ported functions: the runtime's own, and the
  # data layer's, which defines the functions of Hologram.Auth, DB, Entity, Job and Query.
  @runtime_js_paths [
    Path.join([Reflection.root_dir(), "assets", "js", "data_layer.mjs"]),
    Path.join([Reflection.root_dir(), "assets", "js", "ported_functions.mjs"])
  ]

  @tmp_dir Reflection.tmp_dir()

  # The indirect calls of a start function with the given name, on a module the given caller doesn't
  # name, for the arities that args a supervisor adds give it: from the given one to 8.
  defp added_args_starts(caller, function, min_arity) do
    for arity <- min_arity..8 do
      {:indirect_call, caller, {nil, function, arity}, List.duplicate(:other, arity)}
    end
  end

  # The graph Compiler.build_bundle_call_graph!/1 builds for an app with no pages, grown from a copy
  # of the shared graph, so that the project's module info PLT and graph aren't built again.
  defp bundle_call_graph_fixture(full_call_graph, ir_plt) do
    module_info_plt = full_call_graph.module_info_plt

    call_graph =
      start(
        erlang_info_plt: PLT.start(),
        erlang_js_dir: @erlang_js_dir,
        graph: get_graph(full_call_graph),
        module_info_plt: module_info_plt,
        modules: modules(full_call_graph)
      )

    broadcast_callers = PLT.keys(module_info_plt, %{broadcast_caller?: true})
    Compiler.build_reach!(call_graph, ir_plt, narrow_diff_fixture(broadcast_callers, [], []))

    call_graph
  end

  defp call_without_copying_graph(fun) do
    test_pid = self()

    walker =
      spawn_link(fn ->
        receive do
          :run -> send(test_pid, {:result, fun.()})
        end

        # Kept alive until the tracing is turned off, which a dead process would refuse.
        receive do
          :stop -> :ok
        end
      end)

    :erlang.trace_pattern({CallGraph, :get_graph, 1}, true, [:local])
    :erlang.trace(walker, true, [:call])

    try do
      send(walker, :run)

      # A walk of the whole graph takes longer than the default wait.
      assert_receive {:result, result}, 30_000

      # Trace messages arrive asynchronously, so this waits rather than reading the mailbox as it is.
      refute_receive {:trace, ^walker, :call, {CallGraph, :get_graph, _args}}, 200

      result
    after
      :erlang.trace(walker, false, [:call])
      :erlang.trace_pattern({CallGraph, :get_graph, 1}, false, [:local])
      send(walker, :stop)
    end
  end

  # A definition of the public function of the given name with arity 1 whose body is the given
  # expression.
  defp fun_def_ir(name \\ :my_fun, expr) do
    %IR.FunctionDefinition{
      name: name,
      arity: 1,
      visibility: :public,
      clause: %IR.FunctionClause{
        params: [%IR.Variable{name: :x, version: 0}],
        guards: [],
        body: %IR.Block{expressions: [expr]}
      }
    }
  end

  # A call of :io_lib.format/2 with the given format.
  defp format_call_ir(format) do
    %IR.RemoteFunctionCall{
      module: %IR.AtomType{value: :io_lib},
      function: :format,
      args: [format, %IR.ListType{data: []}]
    }
  end

  # The edges of the graph that lead from a function to an option vertex, sorted.
  defp option_edges(call_graph) do
    call_graph
    |> sorted_edges()
    |> Enum.filter(fn {_from_vertex, to_vertex} -> option_vertex?(to_vertex) end)
  end

  # The given MFAs that belong to the database driver.
  defp driver_mfas(mfas) do
    Enum.filter(mfas, fn {module, _function, _arity} ->
      String.starts_with?(inspect(module), ["DBConnection", "Postgrex"])
    end)
  end

  defp indirect_calls(call_graph) do
    call_graph
    |> vertices()
    |> Enum.filter(&match?({:indirect_call, _mfa, _target, _arg_kinds}, &1))
    |> Enum.sort()
  end

  defp list_declared_erlang_deps do
    [@erlang_js_dir, "*.mjs"]
    |> Path.join()
    |> Path.wildcard()
    |> Enum.flat_map(fn file_path ->
      basename = Path.basename(file_path, ".mjs")

      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      module = String.to_atom(basename)

      file_path
      |> File.read!()
      |> String.split("\n")
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.flat_map(&parse_declared_erlang_deps(&1, module))
    end)
  end

  defp list_page_mfas_with_analysis(call_graph, page_module) do
    call_graph
    |> CallGraph.get_graph()
    |> list_page_mfas(page_module, PLT.start(), CallGraph.module_info_plt(call_graph))
  end

  defp list_page_mfas_with_gate(call_graph, page_module, gate) do
    call_graph
    |> CallGraph.get_graph()
    |> list_page_mfas(page_module, PLT.start(), CallGraph.module_info_plt(call_graph), gate: gate)
  end

  defp list_page_types_with_analysis(call_graph, page_module) do
    call_graph
    |> CallGraph.get_graph()
    |> list_page_reach(page_module, PLT.start(), CallGraph.module_info_plt(call_graph))
    |> Map.fetch!(:types)
  end

  # The module info PLT of the fixture app, started once per test run in setup_all (whose
  # process lives for the whole module, so the linked PLT does too) and kept here for the
  # tests that take no context: the call graph functions answer module questions from it
  # instead of loading modules.
  defp module_info_plt_fixture do
    case :persistent_term.get({__MODULE__, :module_info_plt}, nil) do
      nil ->
        module_info_plt = Compiler.build_module_info_plt!(PLT.start(), nil)
        :persistent_term.put({__MODULE__, :module_info_plt}, module_info_plt)
        module_info_plt

      module_info_plt ->
        module_info_plt
    end
  end

  defp narrow_diff_fixture(added_modules, edited_modules, removed_modules) do
    %{
      added_modules: added_modules,
      edited_modules: edited_modules,
      removed_modules: removed_modules
    }
  end

  # An empty call graph whose reach has the given vertices as the ones server code reached.
  defp narrow_diff_server_call_graph(module_info_plt, server_vertices) do
    start(
      module_info_plt: module_info_plt,
      reach: %{
        pending_gated_calls: MapSet.new(),
        pending_impl_candidates: [],
        reached_vertices: MapSet.new(),
        server_vertices: MapSet.new(server_vertices),
        templatables: MapSet.new(),
        types: MapSet.new()
      }
    )
  end

  defp page_entry_mfas(page_module, layout_module) do
    [
      {page_module, :__derived__, 0},
      {page_module, :__layout_module__, 0},
      {page_module, :__layout_props__, 0},
      {page_module, :__params__, 0},
      {page_module, :__route__, 0},
      {page_module, :__state__, 0},
      {page_module, :action, 3},
      {page_module, :template, 0},
      {layout_module, :__derived__, 0},
      {layout_module, :__props__, 0},
      {layout_module, :__state__, 0},
      {layout_module, :action, 3},
      {layout_module, :template, 0}
    ]
  end

  # An End marker paired with the Deps comment under it, yielding one
  # {source, target} per Erlang dependency. Dependencies on Elixir modules are
  # named without a leading colon and are carried by a different table.
  defp parse_declared_erlang_deps([end_line, deps_line], module) do
    with [_match, fun, arity] <- Regex.run(~r{//\s*End\s+(\S+)/(\d+)\s*$}, end_line),
         [_match, deps] <- Regex.run(~r{//\s*Deps:\s*\[(.*)\]\s*$}, deps_line) do
      # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
      source = {module, String.to_atom(fun), String.to_integer(arity)}

      deps
      |> String.split(",", trim: true)
      |> Enum.map(&String.trim/1)
      |> Enum.filter(&String.starts_with?(&1, ":"))
      |> Enum.map(&{source, parse_erlang_mfa(&1)})
    else
      _no_match -> []
    end
  end

  # A name the comment holds may have no edge naming it yet, which is what the
  # test reports - so the atoms are made rather than looked up, or a stale
  # declaration would raise here instead of showing up in the diff.
  # credo:disable-for-lines:5 Credo.Check.Warning.UnsafeToAtom
  defp parse_erlang_mfa(dep) do
    [_match, module, fun, arity] = Regex.run(~r{^:(\w+)\.(\S+)/(\d+)$}, dep)

    {String.to_atom(module), String.to_atom(fun), String.to_integer(arity)}
  end

  # The client's JavaScript sources except the Erlang ports, each with its path under assets/js.
  defp read_client_js_outside_ports do
    js_dir = Path.dirname(@erlang_js_dir)

    file_paths =
      [js_dir, "**", "*.mjs"]
      |> Path.join()
      |> Path.wildcard()

    for file_path <- file_paths,
        not String.starts_with?(file_path, @erlang_js_dir <> "/") do
      {Path.relative_to(file_path, js_dir), File.read!(file_path)}
    end
  end

  # The edges of the given call graph that lead to an OTP vertex or from the given module's one.
  defp otp_edges(call_graph, module) do
    call_graph
    |> sorted_edges()
    |> Enum.filter(fn {source, target} ->
      otp_vertex?(target) or source == otp_vertex(module)
    end)
  end

  # The definition of Protocol1 with my_fun/1 giving a supervisor a child on a module in a variable.
  defp protocol_1_with_child_spec_ir do
    start =
      %IR.TupleType{
        data: [
          %IR.Variable{name: :module, version: 1},
          %IR.AtomType{value: :start_link},
          %IR.ListType{data: [%IR.Variable{name: :x, version: 0}]}
        ]
      }

    function_def = fun_def_ir(%IR.MapType{data: [{%IR.AtomType{value: :start}, start}]})
    assert DynamicCallSites.list_indirect_child_starts(function_def.clause) != []

    put_in(IR.for_module(Protocol1).body.expressions, [function_def])
  end

  # A call graph with pausable execution on, in which only the GenServer Module61 is built.
  defp otp_call_graph_fixture do
    call_graph = %{start(module_info_plt: module_info_plt_fixture()) | pausable_execution?: true}
    build(call_graph, IR.for_module(Module61))
  end

  # The functions of a page whose action/3 calls the given functions, with everything they reach
  # built. Pausable execution is on unless told otherwise.
  defp otp_page_mfas(mfas, ir_plt, pausable_execution? \\ true) do
    call_graph = %{
      start(
        erlang_info_plt: PLT.start(),
        erlang_js_dir: @erlang_js_dir,
        module_info_plt: module_info_plt_fixture()
      )
      | pausable_execution?: pausable_execution?
    }

    add_non_discoverable_edges(call_graph)
    build(call_graph, IR.for_module(Module14))
    build(call_graph, IR.for_module(Module15))
    Enum.each(mfas, &add_edge(call_graph, {Module14, :action, 3}, &1))

    Compiler.build_reach!(call_graph, ir_plt, narrow_diff_fixture([Module14], [], []))

    list_page_mfas_with_analysis(call_graph, Module14)
  end

  # The edges only pausable execution adds to a graph with no modules.
  defp pausable_execution_edges do
    call_graph = %{start() | pausable_execution?: false}
    pausable_call_graph = %{start() | pausable_execution?: true}

    add_non_discoverable_edges(call_graph)
    add_non_discoverable_edges(pausable_call_graph)

    edges(pausable_call_graph) -- edges(call_graph)
  end

  # Builds the given modules into the call graph: the Elixir ones from reach_ir/2, and the Erlang ones
  # from reach_erlang_info/2.
  defp reach_build(call_graph, modules, built_modules) do
    {elixir_modules, erlang_modules} = Enum.split_with(built_modules, &Reflection.alias?/1)
    Enum.each(elixir_modules, &build(call_graph, reach_ir(modules, &1)))

    for module <- erlang_modules do
      info = reach_erlang_info(modules, module)
      build_beam_module(call_graph, module, info, nil)
      PLT.put(call_graph.erlang_info_plt, module, info)
    end
  end

  # A call by the name alone, like mod.format(0, 0).
  defp reach_callee_ir({:by_name, function, arity}) do
    %IR.RemoteFunctionCall{
      module: %IR.Variable{name: :mod, version: 0},
      function: function,
      args: List.duplicate(%IR.IntegerType{value: 0}, arity)
    }
  end

  defp reach_callee_ir({module, function, arity}) do
    %IR.RemoteFunctionCall{
      module: %IR.AtomType{value: module},
      function: function,
      args: List.duplicate(%IR.IntegerType{value: 0}, arity)
    }
  end

  # A call of :io_lib.format/2 with a format that doesn't need the pretty printer.
  defp reach_callee_ir({:light_format, 2}) do
    %IR.RemoteFunctionCall{
      module: %IR.AtomType{value: :io_lib},
      function: :format,
      args: [%IR.StringType{value: "~s"}, %IR.IntegerType{value: 0}]
    }
  end

  defp reach_callee_ir(module), do: %IR.AtomType{value: module}

  # A call graph built the way the compile task builds one into an empty build dir: the roots (the
  # pages and the broadcast callers) first, then the walk. Returns the call graph and the modules
  # the walk built.
  defp reach_cold(modules, roots, pausable_execution? \\ false) do
    call_graph = %{reach_start(modules) | pausable_execution?: pausable_execution?}
    reach_build(call_graph, modules, roots)

    built_modules =
      build_reach(
        call_graph,
        narrow_diff_fixture(roots, [], []),
        &reach_build(call_graph, modules, &1)
      )

    {call_graph, built_modules}
  end

  # reach_modules/0 with a GenServer that the page's template names, whose init/1 calls a helper.
  defp reach_modules_with_server do
    Map.merge(reach_modules(), %{
      ReachTest.GenServer =>
        {%{otp_callbacks: [init: 1], child_spec?: true},
         [
           {:child_spec, 1, []},
           {:init, 1, [{ReachTest.ServerHelper, :fun, 0}]}
         ]},
      ReachTest.Page =>
        {%{page?: true, layout_module: ReachTest.Layout}, [{:template, 0, [ReachTest.GenServer]}]},
      ReachTest.ServerHelper => {%{}, [{:fun, 0, []}]}
    })
  end

  # reach_modules/0 with a component that has a function, whose client code and server code call a
  # helper each.
  defp reach_modules_with_component(server_callees) do
    server_callees
    |> reach_modules_with_server_calls()
    |> Map.merge(%{
      ReachTest.Named =>
        {%{component?: true},
         [
           {:fun, 0, []},
           {:init, 3, [{ReachTest.Late, :fun, 0}]},
           {:template, 0, [{ReachTest.NamedHelper, :fun, 0}]}
         ]}
    })
  end

  # reach_modules/0 where what the page's init/3 calls has the given callees, and the page's template
  # the given ones.
  defp reach_modules_with_server_calls(server_callees, template_callees \\ []) do
    Map.merge(reach_modules(), %{
      ReachTest.Page =>
        {%{page?: true, layout_module: ReachTest.Layout},
         [
           {:init, 3, [{ReachTest.Server, :load, 0}]},
           {:template, 0, template_callees}
         ]},
      ReachTest.Server => {%{}, [{:load, 0, server_callees}]}
    })
  end

  # Grows the call graph for an edit of the given modules, whose new definitions are among the given
  # ones, the way the compile task does. Returns the modules the walk built.
  defp reach_edit(call_graph, modules, edited_modules) do
    ir_plt = PLT.start()

    for module <- edited_modules do
      {info, _functions} = modules[module]
      PLT.put(call_graph.module_info_plt, module, info)
      PLT.put(ir_plt, module, reach_ir(modules, module))
    end

    diff = narrow_diff(call_graph, narrow_diff_fixture([], edited_modules, []))
    patch(call_graph, ir_plt, diff)

    build_reach(call_graph, diff, &reach_build(call_graph, modules, &1))
  end

  # Asserts that the grown call graph holds and reached what a cold walk of the given modules does, and
  # lists the same MFAs for the page.
  defp assert_reach_covers_cold(call_graph, modules, pausable_execution? \\ false) do
    {cold_call_graph, _built_modules} =
      reach_cold(modules, [ReachTest.Page, ReachTest.Caller], pausable_execution?)

    reach = reach_state(call_graph)
    cold_reach = reach_state(cold_call_graph)

    cold_modules = modules(cold_call_graph)
    assert MapSet.subset?(cold_modules, modules(call_graph))
    assert MapSet.subset?(cold_reach.reached_vertices, reach.reached_vertices)

    # The walk of server code stops at OTP vertices, so whether it finds one of a module that client
    # code gets built depends on the round, and nothing reads it.
    cold_server_vertices = MapSet.reject(cold_reach.server_vertices, &otp_vertex?/1)
    assert MapSet.subset?(cold_server_vertices, reach.server_vertices)

    assert list_page_mfas_with_analysis(call_graph, ReachTest.Page) ==
             list_page_mfas_with_analysis(cold_call_graph, ReachTest.Page)
  end

  # The graph every module of the given ones builds, which the walk's graph must answer every
  # listing the same as.
  defp reach_full(modules, pausable_execution? \\ false) do
    call_graph = %{reach_start(modules) | pausable_execution?: pausable_execution?}
    reach_build(call_graph, modules, Map.keys(modules))
    call_graph
  end

  # An implementation of ReachTest.Proto for the given type whose function calls the given callees.
  defp reach_impl(type, callees) do
    {%{
       protocol_implementation?: true,
       implementation_for: type,
       implemented_protocol: ReachTest.Proto
     }, [{:__impl__, 1, []}, {:fun, 1, callees}]}
  end

  # The pages graph of reach_modules_with_schema/0 with the given edges added and with the given
  # functions as the runtime's, and the gate of its pages.
  defp reach_gate(edges, runtime_mfas, opts) do
    ir_plt = opts[:ir_plt] || PLT.start()

    call_graph =
      opts
      |> Keyword.get(:modules, %{})
      |> Enum.into(reach_modules_with_schema())
      |> reach_full()
      |> add_edges(edges)

    runtime = runtime_dynamic_calls(call_graph, runtime_mfas, ir_plt)

    gate = %{
      beam_elixir_modules: MapSet.new(),
      held_types: Keyword.get(opts, :held_types, MapSet.new()),
      ir_plt: ir_plt,
      pausable_execution?: false,
      runtime: runtime
    }

    {remove_runtime_mfas!(call_graph, runtime_mfas), gate}
  end

  # The modules the gate reads for the page of reach_modules_with_schema/0 beyond the page's own
  # reach (see reach_gate/3).
  defp reach_gate_impl_modules(edges, runtime_mfas, opts \\ []) do
    {call_graph, gate} = reach_gate(edges, runtime_mfas, opts)

    call_graph
    |> CallGraph.get_graph()
    |> list_page_reach(
      ReachTest.Page,
      PLT.start(),
      CallGraph.module_info_plt(call_graph),
      gate: gate
    )
    |> Map.fetch!(:impl_modules)
  end

  # What the page of reach_modules_with_schema/0 lists with a gate (see reach_gate/3).
  defp reach_gate_mfas(edges, runtime_mfas, opts \\ []) do
    {call_graph, gate} = reach_gate(edges, runtime_mfas, opts)
    list_page_mfas_with_gate(call_graph, ReachTest.Page, gate)
  end

  # An edge from the function to a call of __changeset__/0 it makes on a module it does not name.
  defp reach_reflection_edge(mfa, kind \\ :open) do
    {mfa, {:dynamic_call, mfa, :__changeset__, 0, kind}}
  end

  # The info of an Erlang module that compiles the given functions, each with what it calls.
  defp erlang_info(compiled, opts \\ []) do
    %{
      beam_md5: "my_beam_md5",
      beam_path: ~c"/my_module.beam",
      beam_stamp: nil,
      compiled: Map.new(compiled, fn {function, calls} -> {function, MapSet.new(calls)} end),
      digest: "my_digest",
      named_types: [],
      otp_callbacks: Keyword.get(opts, :otp_callbacks, []),
      pause_targets: Map.new(compiled, fn {function, _calls} -> {function, MapSet.new()} end),
      records?: Keyword.get(opts, :records?, false),
      skipped: MapSet.new(opts[:skipped] || [])
    }
  end

  # The info of an Erlang module of the given ones, or of one with no functions, which the runtime's
  # own entries can reach.
  defp reach_erlang_info(modules, module) do
    {_info, functions} = Map.get(modules, module, {%{}, []})

    functions
    |> Map.new(fn {name, arity, callees} ->
      calls =
        Enum.map(callees, fn
          @format_by_name -> {:option_by_name, :pretty_print}
          module when is_atom(module) -> {:module, module}
          mfa -> mfa
        end)

      {{name, arity}, calls}
    end)
    |> erlang_info()
  end

  # What list_page_impl_mfas/5 lists for reach_modules/0's page on the graph of the given modules.
  defp reach_impl_mfas(modules) do
    call_graph = reach_full(modules)
    graph = CallGraph.get_graph(call_graph)
    module_info_plt = CallGraph.module_info_plt(call_graph)

    list_page_impl_mfas(
      graph,
      ReachTest.Page,
      PLT.start(),
      module_info_plt,
      page_impl_seeds(graph, module_info_plt)
    )
  end

  # An IR PLT where the template of reach_modules/0's page calls the given function with a module
  # written in the code.
  defp reach_caller_ir_plt({module, function, 1}) do
    call = %IR.RemoteFunctionCall{
      module: %IR.AtomType{value: module},
      function: function,
      args: [%IR.AtomType{value: ReachTest.TypeA}]
    }

    module_def = %IR.ModuleDefinition{
      module: %IR.AtomType{value: ReachTest.Page},
      body: %IR.Block{
        expressions: [
          %IR.FunctionDefinition{
            name: :template,
            arity: 0,
            visibility: :public,
            clause: %IR.FunctionClause{
              params: [],
              guards: [],
              body: %IR.Block{expressions: [call]}
            }
          }
        ]
      }
    }

    PLT.start(items: [{ReachTest.Page, module_def}])
  end

  # The IR of a module of reach_modules/0: a function definition per given function, whose body
  # calls the given functions and names the given modules.
  defp reach_ir(modules, module) do
    {_info, functions} = Map.fetch!(modules, module)

    function_defs =
      Enum.map(functions, fn {name, arity, callees} ->
        %IR.FunctionDefinition{
          name: name,
          arity: arity,
          visibility: :public,
          clause: %IR.FunctionClause{
            params: [],
            guards: [],
            body: %IR.Block{expressions: Enum.map(callees, &reach_callee_ir/1)}
          }
        }
      end)

    %IR.ModuleDefinition{
      module: %IR.AtomType{value: module},
      body: %IR.Block{expressions: function_defs}
    }
  end

  defp reach_module_info_plt(modules) do
    for {module, {info, _functions}} <- modules, Reflection.alias?(module), reduce: PLT.start() do
      plt -> PLT.put(plt, module, info)
    end
  end

  # Starts an empty call graph for the given modules. It has an Erlang info PLT only when some of them
  # are Erlang modules, since with one the walks ask for every Erlang module they reach.
  defp reach_start(modules) do
    module_info_plt = reach_module_info_plt(modules)

    if Enum.all?(modules, fn {module, _definition} -> Reflection.alias?(module) end),
      do: start(module_info_plt: module_info_plt),
      else: start(erlang_info_plt: PLT.start(), module_info_plt: module_info_plt)
  end

  # A small app for the walk: a page whose template calls a protocol function and creates a TypeA
  # struct, and whose init/3 names a component and a plain module; the protocol's implementations for
  # TypeA (reached) and TypeB (not reached); a broadcast caller with one broadcasting function and one
  # that doesn't broadcast; and modules only the unwalked code reaches.
  defp reach_modules do
    %{
      ReachTest.Caller =>
        {%{broadcast_caller?: true},
         [
           {:notify, 0, [{Realtime, :broadcast_action, 2}, {ReachTest.CallerHelper, :fun, 0}]},
           {:other, 0, [{ReachTest.Unreached, :fun, 0}]}
         ]},
      ReachTest.CallerHelper => {%{}, [{:fun, 0, []}]},
      ReachTest.ImplHelper => {%{}, [{:fun, 0, []}]},
      ReachTest.Late => {%{}, [{:fun, 0, []}]},
      ReachTest.Layout => {%{component?: true}, [{:template, 0, []}]},
      ReachTest.Named =>
        {%{component?: true}, [{:template, 0, [{ReachTest.NamedHelper, :fun, 0}]}]},
      ReachTest.NamedHelper => {%{}, [{:fun, 0, []}]},
      ReachTest.Page =>
        {%{page?: true, layout_module: ReachTest.Layout},
         [
           {:init, 3, [{ReachTest.Server, :load, 0}]},
           {:template, 0, [{ReachTest.Proto, :fun, 1}, {ReachTest.TypeA, :__struct__, 0}]}
         ]},
      ReachTest.Plain => {%{}, [{:fun, 0, [{ReachTest.Unreached, :fun, 0}]}]},
      ReachTest.Proto => {%{protocol?: true, protocol_functions: [fun: 1]}, [{:fun, 1, []}]},
      ReachTest.Proto.TypeA =>
        {%{
           protocol_implementation?: true,
           implementation_for: ReachTest.TypeA,
           implemented_protocol: ReachTest.Proto
         }, [{:__impl__, 1, []}, {:fun, 1, [{ReachTest.ImplHelper, :fun, 0}]}]},
      ReachTest.Proto.TypeB =>
        {%{
           protocol_implementation?: true,
           implementation_for: ReachTest.TypeB,
           implemented_protocol: ReachTest.Proto
         }, [{:__impl__, 1, []}, {:fun, 1, [{ReachTest.Unreached, :fun, 0}]}]},
      ReachTest.Server => {%{}, [{:load, 0, [ReachTest.Named, ReachTest.Plain]}]},
      ReachTest.TypeA => {%{struct?: true}, [{:__struct__, 0, []}, {:__struct__, 1, []}]},
      ReachTest.TypeB => {%{struct?: true}, [{:__struct__, 0, []}, {:__struct__, 1, []}]},
      ReachTest.Unreached => {%{}, [{:fun, 0, []}]}
    }
  end

  # reach_modules/0 with a protocol implemented for TypeA that Kernel.inspect/1 calls, and with the
  # page's template calling the given functions besides its own.
  defp reach_modules_with_inspected_protocol(template_callees) do
    Map.merge(reach_modules(), %{
      Kernel => {%{}, [{:inspect, 1, [{ReachTest.Proto3, :fun, 1}]}]},
      ReachTest.Page =>
        {%{page?: true, layout_module: ReachTest.Layout},
         [
           {:init, 3, [{ReachTest.Server, :load, 0}]},
           {:template, 0,
            [{ReachTest.Proto, :fun, 1}, {ReachTest.TypeA, :__struct__, 0} | template_callees]}
         ]},
      ReachTest.Proto3 => {%{protocol?: true, protocol_functions: [fun: 1]}, [{:fun, 1, []}]},
      ReachTest.Proto3.TypeA =>
        {%{
           protocol_implementation?: true,
           implementation_for: ReachTest.TypeA,
           implemented_protocol: ReachTest.Proto3
         }, [{:__impl__, 1, []}, {:fun, 1, []}]}
    })
  end

  # reach_modules/0 with a manually ported function whose Elixir body calls a helper, and with the
  # page's template calling the given functions.
  defp reach_modules_with_ported_function(template_callees) do
    []
    |> reach_modules_with_server_calls([{ReachTest.Proto, :fun, 1} | template_callees])
    |> Map.merge(%{
      Code => {%{}, [{:ensure_compiled, 1, [{ReachTest.PortHelper, :fun, 0}]}, {:fun, 0, []}]},
      ReachTest.PortHelper => {%{}, [{:fun, 0, []}]}
    })
  end

  # reach_modules/0 with a server-only function that calls a helper.
  defp reach_modules_with_server_only_function do
    Map.merge(reach_modules(), %{
      Hologram.DB => {%{}, [{:sql, 3, [{ReachTest.SqlHelper, :fun, 0}]}]},
      ReachTest.SqlHelper => {%{}, [{:fun, 0, []}]}
    })
  end

  # reach_modules/0 with a second protocol that no page, component or runtime code calls: TypeB's
  # implementation of the first protocol calls it, and it is implemented for TypeC, a struct no
  # code names.
  defp reach_modules_with_chunk_only_protocol do
    Map.merge(reach_modules(), %{
      ReachTest.Proto.TypeB =>
        {%{
           protocol_implementation?: true,
           implementation_for: ReachTest.TypeB,
           implemented_protocol: ReachTest.Proto
         }, [{:__impl__, 1, []}, {:fun, 1, [{ReachTest.Proto2, :fun, 1}]}]},
      ReachTest.Proto2 => {%{protocol?: true, protocol_functions: [fun: 1]}, [{:fun, 1, []}]},
      ReachTest.Proto2.TypeC =>
        {%{
           protocol_implementation?: true,
           implementation_for: ReachTest.TypeC,
           implemented_protocol: ReachTest.Proto2
         }, [{:__impl__, 1, []}, {:fun, 1, [{ReachTest.ImplHelper, :fun, 0}]}]},
      ReachTest.TypeC => {%{struct?: true}, [{:__struct__, 0, []}, {:__struct__, 1, []}]}
    })
  end

  # reach_modules/0 with an exception no code names, whose message/1 calls a helper.
  defp reach_modules_with_exception do
    Map.merge(reach_modules(), %{
      ReachTest.Error =>
        {%{exception?: true, struct?: true},
         [
           {:__struct__, 0, []},
           {:__struct__, 1, []},
           {:exception, 1, []},
           {:message, 1, [{ReachTest.MessageHelper, :fun, 0}]}
         ]},
      ReachTest.MessageHelper => {%{}, [{:fun, 0, []}]}
    })
  end

  # reach_modules/0 with the part of :io_lib's modules that leads to the pretty printer, and with the
  # page's template calling the given functions besides its own. The pretty printer itself calls the
  # other given functions.
  defp reach_modules_with_format(template_callees, pretty_callees \\ []) do
    Map.merge(reach_modules(), %{
      ReachTest.Page =>
        {%{page?: true, layout_module: ReachTest.Layout},
         [
           {:init, 3, [{ReachTest.Server, :load, 0}]},
           {:template, 0,
            [{ReachTest.Proto, :fun, 1}, {ReachTest.TypeA, :__struct__, 0} | template_callees]}
         ]},
      :io_lib => {%{}, [{:format, 2, [{:io_lib_format, :print, 12}]}]},
      :io_lib_format => {%{}, [{:print, 12, [@pretty_print]}]},
      :io_lib_pretty => {%{}, [{:print, 2, pretty_callees}]}
    })
  end

  # reach_modules/0 and reach_proto3_modules/0 with an Ecto schema the page's init/3 names.
  defp reach_modules_with_schema do
    reach_modules()
    |> Map.merge(reach_proto3_modules())
    |> Map.merge(%{
      ReachTest.Schema => reach_schema(),
      ReachTest.Server =>
        {%{}, [{:load, 0, [ReachTest.Named, ReachTest.Plain, ReachTest.Schema]}]}
    })
  end

  # The chunk MFAs of reach_modules_with_schema/0 with an implementation of ReachTest.Proto for the
  # schema, which calls ReachTest.ImplHelper, a second schema, and the given edges.
  defp reach_schema_chunk_mfas(edges, client_protocols, runtime_mfas) do
    call_graph =
      reach_modules_with_schema()
      |> Map.merge(%{
        ReachTest.Proto.Schema => reach_impl(ReachTest.Schema, [{ReachTest.ImplHelper, :fun, 0}]),
        ReachTest.Schema2 => reach_schema()
      })
      |> reach_full()
      |> add_edges(edges)

    entries_by_type = list_chunk_entries([ReachTest.Proto], call_graph.module_info_plt)

    list_chunk_mfas_by_type(call_graph, entries_by_type, client_protocols, runtime_mfas)
  end

  defp reach_schema do
    {%{ecto_schema?: true, struct?: true},
     [
       {:__changeset__, 0, []},
       {:__schema__, 1, []},
       {:__schema__, 2, []},
       {:__struct__, 0, []},
       {:__struct__, 1, []}
     ]}
  end

  # A second protocol, which reach_modules/0's code doesn't call, implemented for TypeA.
  defp reach_proto3_modules do
    %{
      ReachTest.Proto3 => {%{protocol?: true, protocol_functions: [fun: 1]}, [{:fun, 1, []}]},
      ReachTest.Proto3.TypeA =>
        {%{
           protocol_implementation?: true,
           implementation_for: ReachTest.TypeA,
           implemented_protocol: ReachTest.Proto3
         }, [{:__impl__, 1, []}, {:fun, 1, []}]}
    }
  end

  # What reach_gate_mfas/3 lists when Exception.message/1 is the runtime's, the page's init/3 names
  # ReachTest.Error too, and the page's template calls Exception.message/1.
  defp reach_exception_gate_mfas(edges, opts \\ []) do
    reach_gate_mfas(
      [{{ReachTest.Page, :template, 0}, {Exception, :message, 1}} | edges],
      [{Exception, :message, 1}],
      reach_exception_opts(opts)
    )
  end

  # The options that add ReachTest.Error, which the page's init/3 names, to reach_gate_mfas/3's graph.
  defp reach_exception_opts(opts \\ []) do
    modules =
      reach_modules_with_exception()
      |> Map.take([ReachTest.Error, ReachTest.MessageHelper])
      |> Map.put(
        ReachTest.Server,
        {%{}, [{:load, 0, [ReachTest.Named, ReachTest.Error, ReachTest.Schema]}]}
      )
      |> Map.merge(Keyword.get(opts, :modules, %{}))

    Keyword.put(opts, :modules, modules)
  end

  # reach_modules/0 with the given implementation of the protocol, for the given type, calling the SQL
  # surface, which calls the driver.
  defp reach_modules_with_sql_impl(impl, type) do
    Map.merge(reach_modules(), %{
      Hologram.DB =>
        {%{},
         [
           {:sql, 1, [{Hologram.DB, :sql, 3}]},
           {:sql, 3, [{Postgrex, :query, 4}]}
         ]},
      Postgrex => {%{}, [{:query, 4, [{DBConnection, :execute, 4}]}]},
      DBConnection => {%{}, [{:execute, 4, []}]},
      impl => reach_impl(type, [{Hologram.DB, :sql, 1}])
    })
  end

  # The pretty printer's functions that the given function of Module58 reaches, in the given graph.
  defp reached_pretty_printer_mfas(call_graph, function, arity) do
    call_graph
    |> get_graph()
    |> reachable_mfas([{Module58, function, arity}], MapSet.new(), module_info_plt_fixture())
    |> Enum.filter(&match?({:io_lib_pretty, _function, _arity}, &1))
    |> Enum.sort()
  end

  defp reach_state(%{pid: pid}), do: Agent.get(pid, & &1.reach)

  setup_all do
    module_info_plt = module_info_plt_fixture()
    ir_plt = Compiler.build_ir_plt()
    full_call_graph = Compiler.build_call_graph(ir_plt, module_info_plt)
    runtime_mfas = CallGraph.list_runtime_mfas(full_call_graph)

    # Listed here rather than in the test that reads them: a test has a 60 s limit, which a busy
    # machine can reach, while setup_all has none.
    bundle_call_graph = bundle_call_graph_fixture(full_call_graph, ir_plt)
    bundle_pattern_makers = list_pattern_makers(bundle_call_graph)

    bundle_runtime_mfas =
      bundle_call_graph
      |> remove_manually_ported_mfas()
      |> list_runtime_mfas()

    [
      bundle_pattern_makers: bundle_pattern_makers,
      bundle_runtime_mfas: bundle_runtime_mfas,
      full_call_graph: full_call_graph,
      ir_plt: ir_plt,
      module_info_plt: module_info_plt,
      runtime_mfas: runtime_mfas
    ]
  end

  setup %{module_info_plt: module_info_plt} do
    [empty_call_graph: start(module_info_plt: module_info_plt)]
  end

  test "add_edge/3", %{empty_call_graph: call_graph} do
    result = add_edge(call_graph, :vertex_1, :vertex_2)
    assert result == call_graph

    graph = get_graph(call_graph)
    assert Digraph.edges(graph) == [{:vertex_1, :vertex_2}]
  end

  test "add_edges/2", %{empty_call_graph: call_graph} do
    edges = [{:a, :b}, {:c, :d}]
    result = add_edges(call_graph, edges)

    assert result == call_graph

    graph = get_graph(call_graph)
    assert Digraph.sorted_edges(graph) == edges
  end

  describe "add_chunk_reflection_mfas/6" do
    @exception_message_edge {{ReachTest.Page, :template, 0}, {Exception, :message, 1}}

    # The reflection functions in the chunks of ReachTest.Schema2, which no code names, on the graph of
    # reach_modules_with_schema/0 with the given edges.
    defp added_functions(edges, opts \\ []) do
      for {ReachTest.Schema2, name, arity} <- add_to_chunks(edges, opts)[ReachTest.Schema2],
          name != :__struct__ do
        {name, arity}
      end
    end

    defp add_to_chunks(edges, opts) do
      runtime_mfas = Keyword.get(opts, :runtime_mfas, [])

      call_graph =
        reach_modules_with_schema()
        |> Map.put(ReachTest.Schema2, reach_schema())
        |> Map.merge(Keyword.get(opts, :modules, %{}))
        |> reach_full()
        |> add_edges(edges)

      call_graph
      |> list_chunk_entries_mfas(runtime_mfas)
      |> add_chunk_reflection_mfas(
        call_graph,
        [ReachTest.Page],
        Keyword.get(opts, :types, MapSet.new()),
        runtime_mfas,
        Keyword.get(opts, :off_rules, MapSet.new())
      )
    end

    # The options that add ReachTest.Error and Exception.message/1, which is the runtime's unless they
    # say otherwise, to add_to_chunks/2's graph.
    defp reach_added_exception_opts(opts \\ []) do
      modules =
        reach_modules_with_exception()
        |> Map.take([ReachTest.Error, ReachTest.MessageHelper])
        |> Map.put(Exception, {%{}, [{:message, 1, []}]})
        |> Map.merge(Keyword.get(opts, :modules, %{}))

      opts
      |> Keyword.put_new(:runtime_mfas, [{Exception, :message, 1}])
      |> Keyword.put(:modules, modules)
    end

    defp list_chunk_entries_mfas(call_graph, runtime_mfas) do
      protocols = MapSet.new([ReachTest.Proto])
      entries_by_type = list_chunk_entries(protocols, CallGraph.module_info_plt(call_graph))

      list_chunk_mfas_by_type(call_graph, entries_by_type, protocols, runtime_mfas)
    end

    test "adds the function a page's client code calls to the chunk of a schema no page names" do
      edges = [reach_reflection_edge({ReachTest.Page, :template, 0})]

      assert add_to_chunks(edges, [])[ReachTest.Schema2] == [
               {ReachTest.Schema2, :__changeset__, 0},
               {ReachTest.Schema2, :__struct__, 0},
               {ReachTest.Schema2, :__struct__, 1}
             ]
    end

    test "counts a call whose module some caller may write in the code" do
      edges = [reach_reflection_edge({ReachTest.Page, :template, 0}, {:param, 0})]

      assert added_functions(edges) == [__changeset__: 0]
    end

    test "adds each function called" do
      page_mfa = {ReachTest.Page, :template, 0}

      edges = [
        {page_mfa, {:dynamic_call, page_mfa, :__schema__, 1, :open}},
        {page_mfa, {:dynamic_call, page_mfa, :__schema__, 2, :open}}
      ]

      assert added_functions(edges) == [__schema__: 1, __schema__: 2]
    end

    test "counts a call in the runtime's code" do
      edges = [reach_reflection_edge({ReachTest.Unreached, :fun, 0})]

      assert added_functions(edges) == []

      assert added_functions(edges, runtime_mfas: [{ReachTest.Unreached, :fun, 0}]) == [
               __changeset__: 0
             ]
    end

    # The page's init/3 names the component that calls the helper.
    test "counts a call in the code of a component a server callback names" do
      edges = [reach_reflection_edge({ReachTest.NamedHelper, :fun, 0})]

      assert added_functions(edges) == [__changeset__: 0]
    end

    # The page's template names TypeA, whose implementation calls the helper.
    test "counts a call in a protocol implementation for a type a page's client code names" do
      edges = [reach_reflection_edge({ReachTest.ImplHelper, :fun, 0})]

      assert added_functions(edges) == [__changeset__: 0]
    end

    # The page's init/3 leads to the code that names the schema.
    test "counts a call in a protocol implementation for a type a page's server callback names" do
      edges = [reach_reflection_edge({ReachTest.Proto.Schema, :fun, 1})]
      modules = %{ReachTest.Proto.Schema => reach_impl(ReachTest.Schema, [])}

      assert added_functions(edges, modules: modules) == [__changeset__: 0]
    end

    # The page names the component only through the implementation for the type its init/3 names.
    test "counts a call in an implementation for a type only the server callback of a component an implementation reaches names" do
      edges = [reach_reflection_edge({ReachTest.Proto.TypeB, :fun, 1})]

      modules = %{
        ReachTest.ImplComponent =>
          {%{component?: true}, [{:init, 3, [ReachTest.TypeB]}, {:template, 0, []}]},
        ReachTest.Proto.Schema => reach_impl(ReachTest.Schema, [ReachTest.ImplComponent])
      }

      assert added_functions(edges, modules: modules) == [__changeset__: 0]
    end

    test "counts a call in a protocol implementation for one of the given types" do
      edges = [reach_reflection_edge({ReachTest.Proto.TypeB, :fun, 1})]

      assert added_functions(edges, types: MapSet.new([ReachTest.TypeB])) == [__changeset__: 0]
    end

    # No page calls ReachTest.Proto3.
    test "counts a call in an implementation of a protocol only the runtime dispatches" do
      edges = [reach_reflection_edge({ReachTest.Proto3.TypeA, :fun, 1})]

      assert added_functions(edges) == []

      assert added_functions(edges, runtime_mfas: [{ReachTest.Proto3, :fun, 1}]) == [
               __changeset__: 0
             ]
    end

    test "counts a call in the code of an option rule that is off" do
      modules =
        []
        |> reach_modules_with_format()
        |> Map.take([:io_lib, :io_lib_format, :io_lib_pretty])

      edges = [
        {{ReachTest.Page, :template, 0}, {:io_lib_format, :print, 12}},
        reach_reflection_edge(@pretty_print)
      ]

      assert added_functions(edges, modules: modules) == []

      assert added_functions(edges, modules: modules, off_rules: MapSet.new([:pretty_print])) == [
               __changeset__: 0
             ]
    end

    test "adds nothing for a call in a protocol implementation for a type no page holds" do
      edges = [reach_reflection_edge({ReachTest.Proto.TypeB, :fun, 1})]

      assert added_functions(edges) == []
    end

    # No code names ReachTest.Error, which has no protocol implementation.
    test "counts a call in the message/1 of an exception among the given types when a page calls Exception.message/1" do
      edges = [reach_reflection_edge({ReachTest.MessageHelper, :fun, 0})]
      opts = reach_added_exception_opts(types: MapSet.new([ReachTest.Error]))

      assert added_functions([@exception_message_edge | edges], opts) == [__changeset__: 0]
    end

    test "counts a call in the message/1 of an exception a page's client code names" do
      edges = [
        @exception_message_edge,
        {{ReachTest.Page, :template, 0}, {ReachTest.Error, :__struct__, 0}},
        reach_reflection_edge({ReachTest.MessageHelper, :fun, 0})
      ]

      assert added_functions(edges, reach_added_exception_opts()) == [__changeset__: 0]
    end

    test "counts a call in the message/1 of an exception a page's server callback names" do
      edges = [
        @exception_message_edge,
        {{ReachTest.Server, :load, 0}, ReachTest.Error},
        reach_reflection_edge({ReachTest.MessageHelper, :fun, 0})
      ]

      assert added_functions(edges, reach_added_exception_opts()) == [__changeset__: 0]
    end

    # The page's init/3 names the component that calls the helper.
    test "counts a call in the message/1 of an exception when only a component a server callback names calls Exception.message/1" do
      edges = [
        {{ReachTest.NamedHelper, :fun, 0}, {Exception, :message, 1}},
        reach_reflection_edge({ReachTest.MessageHelper, :fun, 0})
      ]

      opts = reach_added_exception_opts(types: MapSet.new([ReachTest.Error]))

      assert added_functions(edges, opts) == [__changeset__: 0]
    end

    # The first exception's message/1 reaches a component whose init/3 names the second one.
    test "counts a call in the message/1 of an exception only another exception's message/1 leads to" do
      edges = [
        @exception_message_edge,
        {{ReachTest.MessageHelper, :fun, 0}, {ReachTest.ImplComponent, :template, 0}},
        reach_reflection_edge({ReachTest.Error2, :message, 1})
      ]

      modules = %{
        ReachTest.Error2 =>
          {%{exception?: true, struct?: true}, [{:exception, 1, []}, {:message, 1, []}]},
        ReachTest.ImplComponent =>
          {%{component?: true}, [{:init, 3, [ReachTest.Error2]}, {:template, 0, []}]}
      }

      opts =
        reach_added_exception_opts(modules: modules, types: MapSet.new([ReachTest.Error]))

      assert added_functions(edges, opts) == [__changeset__: 0]
    end

    test "adds nothing for a call in the message/1 of an exception when no page calls Exception.message/1" do
      # A function no page reaches calls it, and so does one of the runtime's that the page reaches.
      edges = [
        {{ReachTest.Unreached, :fun, 0}, {Exception, :message, 1}},
        {{ReachTest.NamedHelper, :fun, 0}, {Exception, :message, 1}},
        reach_reflection_edge({ReachTest.MessageHelper, :fun, 0})
      ]

      opts =
        reach_added_exception_opts(
          runtime_mfas: [{Exception, :message, 1}, {ReachTest.NamedHelper, :fun, 0}],
          types: MapSet.new([ReachTest.Error])
        )

      assert added_functions(edges, opts) == []
    end

    test "adds nothing for a call in the message/1 of an exception when only a struct's implementation calls Exception.message/1" do
      edges = [
        {{ReachTest.Proto.TypeA, :fun, 1}, {Exception, :message, 1}},
        reach_reflection_edge({ReachTest.MessageHelper, :fun, 0})
      ]

      opts = reach_added_exception_opts(types: MapSet.new([ReachTest.Error]))

      assert added_functions(edges, opts) == []
    end

    test "adds nothing for a call in the message/1 of an exception no page holds" do
      edges = [
        @exception_message_edge,
        reach_reflection_edge({ReachTest.MessageHelper, :fun, 0})
      ]

      opts = reach_added_exception_opts()
      error_mfas = add_to_chunks(edges, opts)[ReachTest.Error]

      assert {ReachTest.MessageHelper, :fun, 0} in error_mfas
      assert added_functions(edges, opts) == []
    end

    test "adds nothing for a call only server code makes" do
      edges = [reach_reflection_edge({ReachTest.Server, :load, 0})]

      assert added_functions(edges) == []
    end

    test "adds nothing to the chunk of a struct that is no Ecto schema" do
      edges = [reach_reflection_edge({ReachTest.Page, :template, 0})]

      assert add_to_chunks(edges, [])[ReachTest.TypeB] == [
               {ReachTest.Proto.TypeB, :__impl__, 1},
               {ReachTest.Proto.TypeB, :fun, 1},
               {ReachTest.TypeB, :__struct__, 0},
               {ReachTest.TypeB, :__struct__, 1},
               {ReachTest.Unreached, :fun, 0}
             ]
    end

    test "gives no chunk to a module with the reflection functions that is no struct" do
      edges = [reach_reflection_edge({ReachTest.Page, :template, 0})]
      {info, functions} = reach_schema()
      modules = %{ReachTest.NoStruct => {Map.delete(info, :struct?), functions}}

      mfas_by_type = add_to_chunks(edges, modules: modules)

      assert Map.has_key?(mfas_by_type, ReachTest.Schema2)
      refute Map.has_key?(mfas_by_type, ReachTest.NoStruct)
    end

    test "leaves out a function the runtime holds" do
      edges = [reach_reflection_edge({ReachTest.Page, :template, 0})]
      runtime_mfas = [{ReachTest.Schema2, :__changeset__, 0}]

      assert added_functions(edges, runtime_mfas: runtime_mfas) == []
    end

    # The pages and the off rules are listed from the graph.
    test "leaves the graph as it was" do
      call_graph =
        reach_modules_with_schema()
        |> reach_full()
        |> add_edges([reach_reflection_edge({ReachTest.Page, :template, 0})])

      graph = get_graph(call_graph)

      mfas_by_type =
        add_chunk_reflection_mfas(
          %{},
          call_graph,
          [ReachTest.Page],
          MapSet.new([ReachTest.TypeB]),
          [],
          MapSet.new([:pretty_print])
        )

      assert {ReachTest.Schema, :__changeset__, 0} in mfas_by_type[ReachTest.Schema]
      assert get_graph(call_graph) == graph
    end

    test "gives a chunk to a schema whose struct functions the runtime holds" do
      edges = [reach_reflection_edge({ReachTest.Page, :template, 0})]
      runtime_mfas = [{ReachTest.Schema2, :__struct__, 0}, {ReachTest.Schema2, :__struct__, 1}]

      assert add_to_chunks(edges, runtime_mfas: runtime_mfas)[ReachTest.Schema2] == [
               {ReachTest.Schema2, :__changeset__, 0}
             ]
    end

    test "lists a function the schema's chunk already has once" do
      edges = [
        reach_reflection_edge({ReachTest.Page, :template, 0}),
        reach_reflection_edge({ReachTest.Proto.Schema2, :fun, 1})
      ]

      modules = %{ReachTest.Proto.Schema2 => reach_impl(ReachTest.Schema2, [])}

      assert added_functions(edges, modules: modules) == [__changeset__: 0]
    end
  end

  describe "add_non_discoverable_edges/1" do
    test "adds @erlang_mfa_edges to the call graph", %{empty_call_graph: call_graph} do
      add_non_discoverable_edges(call_graph)

      assert has_edge?(call_graph, {:binary, :match, 2}, {:binary, :match, 3})
    end

    test "adds @edges_used_by_client_runtime to the call graph", %{empty_call_graph: call_graph} do
      add_non_discoverable_edges(call_graph)

      assert has_edge?(call_graph, {Exception, :blame, 3}, {FunctionClauseError, :blame, 2})

      assert has_edge?(
               call_graph,
               {:logger, :_format_gen_server_reason, 1},
               {Exception, :format_exit, 1}
             )
    end

    test "adds @dynamic_dispatch_edges to the call graph", %{empty_call_graph: call_graph} do
      add_non_discoverable_edges(call_graph)

      assert has_edge?(call_graph, {Date, :new, 4}, {Calendar.ISO, :valid_date?, 3})
    end

    test "adds an edge to the port that styles ANSI codes from the IO.ANSI functions that return them",
         %{empty_call_graph: call_graph} do
      add_non_discoverable_edges(call_graph)

      port = {:io, :_style_ansi_text, 2}

      for {function, arity} <- [
            clear: 0,
            color: 1,
            color: 3,
            color_background: 1,
            cursor: 2,
            cursor_up: 0,
            cursor_up: 1,
            light_red_background: 0,
            overlined: 0,
            red: 0,
            reset: 0
          ] do
        assert has_edge?(call_graph, {IO.ANSI, function, arity}, port)
      end

      for {function, arity} <- [
            enabled?: 0,
            format: 1,
            format: 2,
            format_fragment: 1,
            format_fragment: 2,
            syntax_colors: 0
          ] do
        refute has_edge?(call_graph, {IO.ANSI, function, arity}, port)
      end
    end

    test "adds an edge to the port that explains format errors from the :io functions that take a format",
         %{empty_call_graph: call_graph} do
      add_non_discoverable_edges(call_graph)

      port = {:erl_stdlib_errors, :_check_io_format, 3}

      for name <- [:format, :fwrite], arity <- 1..3 do
        assert has_edge?(call_graph, {:io, name, arity}, port)
      end

      # It would put the port in every app.
      refute has_edge?(call_graph, {:erl_stdlib_errors, :_format_io_error, 3}, port)
    end

    test "adds edges to the :io_lib functions the printing functions of :io name in their requests",
         %{empty_call_graph: call_graph} do
      add_non_discoverable_edges(call_graph)

      for name <- [:format, :fwrite], arity <- 1..3 do
        assert has_edge?(call_graph, {:io, name, arity}, {:io_lib, :format, 2})
      end

      for arity <- 1..2 do
        assert has_edge?(call_graph, {:io, :write, arity}, {:io_lib, :write, 1})
      end

      # The app gives them the whole request.
      edges =
        call_graph
        |> get_graph()
        |> Digraph.sorted_edges()

      refute Enum.any?(edges, fn {source, _target} ->
               match?({:io, name, _arity} when name in [:request, :requests], source)
             end)
    end

    test "adds edges to exception/1 of the exceptions elixir_errors raises", %{
      empty_call_graph: call_graph
    } do
      add_non_discoverable_edges(call_graph)

      assert has_edge?(
               call_graph,
               {:elixir_errors, :compile_error, 3},
               {CompileError, :exception, 1}
             )

      for module <- [MismatchedDelimiterError, SyntaxError, TokenMissingError] do
        assert has_edge?(call_graph, {:elixir_errors, :parse_error, 5}, {module, :exception, 1})
      end
    end

    test "adds edges to the normal form functions string:equal/4 calls by the name it's given", %{
      empty_call_graph: call_graph
    } do
      add_non_discoverable_edges(call_graph)

      for caller <- [:equal_norm, :equal_norm_nocase], form <- [:nfc, :nfd, :nfkc, :nfkd] do
        assert has_edge?(call_graph, {:string, caller, 3}, {:unicode_util, form, 1})
      end
    end

    # A server without its handle_info/2 or terminate/2 still runs, so a run doesn't show a missing edge.
    test "adds the edges of the calls OTP servers make dynamically", %{
      empty_call_graph: call_graph
    } do
      add_non_discoverable_edges(%{call_graph | pausable_execution?: true})

      callbacks = [handle_call: 3, handle_cast: 2, handle_info: 2, init: 1, terminate: 2]

      supervisor_edges =
        for from <- [
              {:hologram_kernel, :run, 0},
              {:supervisor, :start_link, 2},
              {:supervisor, :start_link, 3}
            ],
            {name, arity} <- callbacks,
            do: {from, {:supervisor, name, arity}}

      server_edges =
        for {module, start_arity} <- [auth: 0, net_kernel: 1, timer: 0],
            {name, arity} <- callbacks,
            do: {{module, :start_link, start_arity}, {module, name, arity}}

      gen_server_edges =
        for name <- [:start, :start_link, :start_monitor],
            arity <- [3, 4],
            do: {{:gen_server, name, arity}, {:gen_server, :init_it, 6}}

      gen_statem_edges =
        for name <- [:start, :start_link, :start_monitor],
            arity <- [3, 4],
            do: {{:gen_statem, name, arity}, {:gen_statem, :init_it, 6}}

      gen_event_edges =
        for name <- [:start, :start_link, :start_monitor],
            arity <- 0..2,
            do: {{:gen_event, name, arity}, {:gen_event, :init_it, 6}}

      bridge_edges =
        for start_arity <- [2, 3],
            {name, arity} <- callbacks,
            do:
              {{:supervisor_bridge, :start_link, start_arity}, {:supervisor_bridge, name, arity}}

      # sys calls them on the module the server gives it.
      system_edges =
        for {module, _function, _arity} = from <- [
              {:gen_event, :decode_msg, 7},
              {:gen_server, :decode_msg, 6},
              {:gen_statem, :loop_msg, 4}
            ],
            {name, arity} <- [
              system_continue: 3,
              system_get_state: 1,
              system_replace_state: 2,
              system_terminate: 4
            ],
            do: {from, {module, name, arity}}

      # elixir_config starts with the first call of one of these.
      elixir_config_edges =
        for {name, arity} <- [get_and_put: 2, put: 2, serial: 1, update: 2],
            do: {{:elixir_config, name, arity}, {:hologram_kernel, :start_elixir_config, 1}}

      elixir_edges = [
        {{DynamicSupervisor, :start_link, 1}, {Supervisor.Default, :init, 1}},
        {{Supervisor, :start_link, 2}, {Supervisor.Default, :init, 1}},
        {{Task.Supervisor, :start_child_with_spec, 4}, {Task.Supervised, :start_link, 2}},
        {{Task.Supervisor, :start_child_with_spec, 4}, {Task.Supervised, :start_link, 3}},
        {{Task.Supervisor, :start_link, 1}, {Task.Supervisor, :init, 1}}
      ]

      other_edges = [
        {{GenServer, :start, 3}, {:gen_server, :init_it, 6}},
        {{GenServer, :start_link, 3}, {:gen_server, :init_it, 6}},
        {{:erl_distribution, :init, 1}, {:auth, :start_link, 0}},
        {{:erl_distribution, :init, 1}, {:net_kernel, :start_link, 1}},
        {{:erl_distribution, :start, 1}, {:erl_distribution, :start_link, 1}},
        {{:erl_distribution, :start_link, 1}, {:erl_distribution, :init, 1}},
        {{:hologram_kernel, :run, 0}, {:hologram_kernel, :init, 1}},
        {{:hologram_kernel, :start_elixir_config, 1}, {:elixir_config, :handle_call, 3}},
        {{:hologram_kernel, :start_elixir_config, 1}, {:elixir_config, :handle_cast, 2}},
        {{:hologram_kernel, :start_elixir_config, 1}, {:gen_server, :enter_loop, 4}},
        {{:hologram_kernel, :start_erl_signal_server, 1}, {:gen_event, :init_it, 6}},
        {{:hologram_kernel, :start_kernel_sup, 1}, {:hologram_kernel, :run, 0}},
        {{:timer, :do_start, 0}, {:timer, :start_link, 0}}
      ]

      edges =
        supervisor_edges ++
          server_edges ++
          gen_server_edges ++
          gen_statem_edges ++
          gen_event_edges ++
          bridge_edges ++
          system_edges ++
          elixir_config_edges ++
          elixir_edges ++
          other_edges

      for {from, to} <- edges do
        assert has_edge?(call_graph, from, to)
      end

      # Some edges start at private functions, whose arity can change with OTP.
      gen_event_info = CompiledErlang.info(:gen_event, @erlang_js_dir)
      assert {:sys, :handle_system_msg, 7} in gen_event_info.compiled[{:decode_msg, 7}]

      gen_server_info = CompiledErlang.info(:gen_server, @erlang_js_dir)
      assert {:sys, :handle_system_msg, 7} in gen_server_info.compiled[{:decode_msg, 6}]

      gen_statem_info = CompiledErlang.info(:gen_statem, @erlang_js_dir)
      assert {:sys, :handle_system_msg, 7} in gen_statem_info.compiled[{:loop_msg, 4}]

      task_supervisor_info = CompiledErlang.info(Task.Supervisor, @erlang_js_dir)

      assert {GenServer, :call, 3} in task_supervisor_info.compiled[{:start_child_with_spec, 4}]

      timer_info = CompiledErlang.info(:timer, @erlang_js_dir)
      assert {:supervisor, :start_child, 2} in timer_info.compiled[{:do_start, 0}]

      # Every process proc_lib starts runs init_p/5, so an edge from it would ship gen_server to pages
      # with no server.
      refute has_edge?(call_graph, {:proc_lib, :init_p, 5}, {:gen, :init_it, 6})
      refute has_edge?(call_graph, {:proc_lib, :init_p, 5}, {:gen, :init_it, 7})
    end

    test "elixir_config is reached only from the functions that call it", %{
      empty_call_graph: call_graph
    } do
      pausable_call_graph = %{call_graph | pausable_execution?: true}
      add_non_discoverable_edges(pausable_call_graph)

      info = CompiledErlang.info(:elixir_config, @erlang_js_dir)
      build_beam_module(pausable_call_graph, :elixir_config, info, nil)

      reaches_server? = fn function, arity ->
        call_graph
        |> get_graph()
        |> Digraph.reachable([{:elixir_config, function, arity}])
        |> Enum.any?(fn {module, _function, _arity} ->
          module in [:gen_server, :hologram_kernel]
        end)
      end

      for {name, arity} <- [get_and_put: 2, put: 2, serial: 1, update: 2] do
        assert reaches_server?.(name, arity)
      end

      for {name, arity} <- [get: 1, get: 2, identifier_tokenizer: 0, is_bootstrap: 0] do
        assert has_vertex?(call_graph, {:elixir_config, name, arity})
        refute reaches_server?.(name, arity)
      end
    end

    test "both ends of the edges only pausable execution needs exist in the running version" do
      functions = fn module ->
        {:ok, {^module, chunks}} =
          module
          |> :code.which()
          |> :beam_lib.chunks([:exports, :locals])

        Enum.flat_map(chunks, fn {_chunk, functions} -> functions end)
      end

      edges = pausable_execution_edges()
      mfas = Enum.flat_map(edges, fn {from, to} -> [from, to] end)

      functions_by_module =
        mfas
        |> Enum.map(&elem(&1, 0))
        |> Enum.uniq()
        |> Map.new(&{&1, functions.(&1)})

      missing_mfas =
        Enum.reject(mfas, fn {module, function, arity} ->
          {function, arity} in functions_by_module[module]
        end)

      assert missing_mfas == []
    end

    test "adds no edges only pausable execution needs when it's off", %{
      empty_call_graph: call_graph
    } do
      add_non_discoverable_edges(call_graph)

      from_modules =
        pausable_execution_edges()
        |> Enum.map(fn {{module, _function, _arity}, _to} -> module end)
        |> Enum.uniq()
        |> Enum.sort()

      assert from_modules == [
               DynamicSupervisor,
               GenServer,
               Supervisor,
               Task.Supervisor,
               :auth,
               :elixir_config,
               :erl_distribution,
               :gen_event,
               :gen_server,
               :gen_statem,
               :hologram_kernel,
               :io,
               :net_kernel,
               :supervisor,
               :supervisor_bridge,
               :timer
             ]

      refute has_edge?(call_graph, {:supervisor, :start_link, 2}, {:supervisor, :init, 1})
      assert has_edge?(call_graph, {Date, :new, 4}, {Calendar.ISO, :valid_date?, 3})
    end

    test "adds an edge from each async ported Erlang function to the callback call vertex", %{
      empty_call_graph: call_graph
    } do
      add_non_discoverable_edges(call_graph)

      for mfa <- async_ported_erlang_mfas() do
        assert has_edge?(call_graph, mfa, callback_call_vertex())
      end

      refute has_edge?(call_graph, {:lists, :reverse, 2}, callback_call_vertex())
    end

    test "adds edges to the option vertices from the by-name ones and the logger", %{
      empty_call_graph: call_graph
    } do
      add_non_discoverable_edges(call_graph)

      assert option_edges(call_graph) == [
               {option_by_name_vertex(:pretty_print), option_vertex(:pretty_print)},
               {option_by_name_vertex(:unknown_feature), option_vertex(:unknown_feature)},
               {{:logger, :_format_message, 2}, option_vertex(:pretty_print)}
             ]
    end

    # The lookup is what makes a page carry the list of its atoms.
    test "leads to the lookup of existing atoms from binary_to_term/2, and not from binary_to_term/1",
         %{empty_call_graph: call_graph} do
      add_non_discoverable_edges(call_graph)

      graph = get_graph(call_graph)
      lookup = {:erlang, :_existing_atom, 1}

      assert lookup in Digraph.reachable(graph, [{:erlang, :binary_to_term, 2}])
      refute lookup in Digraph.reachable(graph, [{:erlang, :binary_to_term, 1}])
    end

    # The callers of a function without an edge to an option vertex have to be checked instead.
    test "only edges from :io's functions that take a format and the logger lead to guarded functions",
         %{empty_call_graph: call_graph} do
      add_non_discoverable_edges(call_graph)

      from_vertices =
        for {from_vertex, {module, function, arity}} <- sorted_edges(call_graph),
            args = List.duplicate(:unknown, arity),
            FixedOptions.call_signs(from_vertex, {:fixed, module}, {:fixed, function}, args) != [] do
          from_vertex
        end

      logger_formatting = {:logger, :_format_message, 2}

      io_functions = for name <- [:format, :fwrite], arity <- 1..3, do: {:io, name, arity}

      assert Enum.sort(from_vertices) == Enum.sort([logger_formatting | io_functions])

      assert has_edge?(call_graph, logger_formatting, option_vertex(:pretty_print))
    end
  end

  test "add_vertex/2", %{empty_call_graph: call_graph} do
    result = add_vertex(call_graph, :vertex_3)
    assert result == call_graph

    graph = get_graph(call_graph)
    assert Digraph.vertices(graph) == [:vertex_3]
  end

  describe "beam_elixir_module?/2" do
    test "every Elixir module and no Erlang one, for :all" do
      assert beam_elixir_module?(:all, Module9)
      assert beam_elixir_module?(:all, Enum)
      refute beam_elixir_module?(:all, :lists)
    end

    test "the members, for a set" do
      beam_elixir_modules = MapSet.new([Module9])

      assert beam_elixir_module?(beam_elixir_modules, Module9)
      refute beam_elixir_module?(beam_elixir_modules, Enum)
    end
  end

  describe "broadcast_caller_analysis/2" do
    test "collects component modules referenced in broadcast caller code" do
      graph =
        Digraph.new()
        |> Digraph.add_edge({Module5, :my_fun, 0}, {Realtime, :broadcast_action, 2})
        |> Digraph.add_edge({Module5, :my_fun, 0}, Module15)
        |> Digraph.add_edge({Module6, :my_fun, 0}, {Realtime, :broadcast_action_except, 3})
        |> Digraph.add_edge({Module6, :my_fun, 0}, Module4)

      result = broadcast_caller_analysis(graph, module_info_plt_fixture())

      assert Enum.sort(result.referenced_components) == [Module15, Module4]
    end

    test "collects component modules referenced in code that queues a broadcast" do
      graph =
        Digraph.new()
        |> Digraph.add_edge({Module5, :command, 3}, {Component, :put_broadcast, 3})
        |> Digraph.add_edge({Module5, :command, 3}, Module15)
        |> Digraph.add_edge({Module6, :command, 3}, {Component, :put_broadcast, 4})
        |> Digraph.add_edge({Module6, :command, 3}, Module4)

      result = broadcast_caller_analysis(graph, module_info_plt_fixture())

      assert Enum.sort(result.referenced_components) == [Module15, Module4]
    end

    test "collects component modules referenced in code that queues a broadcast with exclusions" do
      graph =
        Digraph.new()
        |> Digraph.add_edge({Module5, :command, 3}, {Component, :put_broadcast_except, 4})
        |> Digraph.add_edge({Module5, :command, 3}, Module15)
        |> Digraph.add_edge({Module6, :command, 3}, {Component, :put_broadcast_except, 5})
        |> Digraph.add_edge({Module6, :command, 3}, Module4)

      result = broadcast_caller_analysis(graph, module_info_plt_fixture())

      assert Enum.sort(result.referenced_components) == [Module15, Module4]
    end

    test "doesn't collect non-component modules referenced in broadcast caller code" do
      graph =
        Digraph.new()
        |> Digraph.add_edge({Module5, :my_fun, 0}, {Realtime, :broadcast_action, 2})
        |> Digraph.add_edge({Module5, :my_fun, 0}, Module12)

      result = broadcast_caller_analysis(graph, module_info_plt_fixture())

      assert result.referenced_components == []
    end

    test "doesn't collect page modules referenced in broadcast caller code" do
      graph =
        Digraph.new()
        |> Digraph.add_edge({Module5, :my_fun, 0}, {Realtime, :broadcast_action, 2})
        |> Digraph.add_edge({Module5, :my_fun, 0}, Module14)

      result = broadcast_caller_analysis(graph, module_info_plt_fixture())

      assert result.referenced_components == []
    end

    test "returns no components when there are no broadcast callers" do
      graph = Digraph.add_edge(Digraph.new(), {Module5, :my_fun, 0}, Module15)

      result = broadcast_caller_analysis(graph, module_info_plt_fixture())

      assert result.referenced_components == []
    end

    test "doesn't traverse through protocol function vertices" do
      graph =
        Digraph.new()
        |> Digraph.add_edge({Module5, :my_fun, 0}, {Realtime, :broadcast_action, 3})
        |> Digraph.add_edge({Module5, :my_fun, 0}, {Protocol1, :my_fun, 1})
        |> Digraph.add_edge({Protocol1, :my_fun, 1}, Module15)

      result = broadcast_caller_analysis(graph, module_info_plt_fixture())

      refute Module15 in result.referenced_components
    end

    test "knows a protocol function from the PLT function list without calling the protocol" do
      protocol = Hologram.Test.Fixtures.Compiler.CallGraph.NoSuchProtocol

      graph =
        Digraph.new()
        |> Digraph.add_edge({Module5, :my_fun, 0}, {Realtime, :broadcast_action, 3})
        |> Digraph.add_edge({Module5, :my_fun, 0}, {protocol, :my_fun, 1})
        |> Digraph.add_edge({protocol, :my_fun, 1}, Module15)

      without_entry = broadcast_caller_analysis(graph, module_info_plt_fixture())
      assert Module15 in without_entry.referenced_components

      module_info_plt = PLT.clone(module_info_plt_fixture())

      PLT.put(module_info_plt, protocol, %{
        protocol?: true,
        protocol_functions: [my_fun: 1]
      })

      with_entry = broadcast_caller_analysis(graph, module_info_plt)
      refute Module15 in with_entry.referenced_components
    end

    test "doesn't traverse through OTP vertices" do
      result =
        otp_call_graph_fixture()
        |> add_edge({Module5, :my_fun, 0}, {Realtime, :broadcast_action, 2})
        |> add_edge({Module5, :my_fun, 0}, Module15)
        |> add_edge({Module5, :my_fun, 0}, Module61)
        |> get_graph()
        |> broadcast_caller_analysis(module_info_plt_fixture())

      assert result.referenced_components == [Module15]
    end
  end

  describe "build/3" do
    test "adds no module edges for a module absent from the module infos" do
      call_graph = start()
      ir = IR.for_module(Module14)

      build(call_graph, ir)

      refute has_edge?(call_graph, Module14, {Module14, :__route__, 0})
      refute has_edge?(call_graph, Module14, {Module14, :__params__, 0})
    end

    test "adds the module edges for a module present in the module infos", %{
      empty_call_graph: call_graph
    } do
      ir = IR.for_module(Module14)

      build(call_graph, ir)

      assert has_edge?(call_graph, Module14, {Module14, :__route__, 0})
      assert has_edge?(call_graph, Module14, {Module14, :__params__, 0})
    end

    test "atom type IR, which is not an alias", %{empty_call_graph: call_graph} do
      ir = %IR.AtomType{value: :abc}
      result = build(call_graph, ir, :vertex_1)

      assert result == call_graph

      assert vertices(call_graph) == []
      assert edges(call_graph) == []
    end

    test "atom type IR, which is the name of a server started on demand" do
      for {name, starter} <- [
            erl_signal_server: {:hologram_kernel, :start_erl_signal_server, 1},
            kernel_sup: {:hologram_kernel, :start_kernel_sup, 1}
          ] do
        call_graph = start()
        ir = %IR.AtomType{value: name}

        build(call_graph, ir, :vertex_1)
        assert edges(call_graph) == []

        pausable_call_graph = %{call_graph | pausable_execution?: true}

        assert build(pausable_call_graph, ir, :vertex_1) == pausable_call_graph
        assert edges(call_graph) == [{:vertex_1, starter}]
      end
    end

    test "atom type IR, which as an alias of a non-existing module", %{
      empty_call_graph: call_graph
    } do
      ir = %IR.AtomType{value: Aaa.Bbb}
      result = build(call_graph, ir, :vertex_1)

      assert result == call_graph

      assert sorted_vertices(call_graph) == [Aaa.Bbb, :vertex_1]
      assert edges(call_graph) == [{:vertex_1, Aaa.Bbb}]
    end

    test "atom type IR, which is an alias of an existing non-templatable module", %{
      empty_call_graph: call_graph
    } do
      ir = %IR.AtomType{value: Module1}
      result = build(call_graph, ir, :vertex_1)

      assert result == call_graph

      assert sorted_vertices(call_graph) == [Module1, :vertex_1]
      assert edges(call_graph) == [{:vertex_1, Module1}]
    end

    test "atom type IR, which is an alias of a page module", %{empty_call_graph: call_graph} do
      ir = %IR.AtomType{value: Module2}
      result = build(call_graph, ir, :vertex_1)

      assert result == call_graph

      assert sorted_vertices(call_graph) == [Module2, :vertex_1]
      assert sorted_edges(call_graph) == [{:vertex_1, Module2}]
    end

    test "atom type IR, which is an alias of a layout module", %{empty_call_graph: call_graph} do
      ir = %IR.AtomType{value: Module3}
      result = build(call_graph, ir, :vertex_1)

      assert result == call_graph

      assert sorted_vertices(call_graph) == [Module3, :vertex_1]
      assert sorted_edges(call_graph) == [{:vertex_1, Module3}]
    end

    test "atom type IR, which is an alias of a component module", %{empty_call_graph: call_graph} do
      ir = %IR.AtomType{value: Module4}
      result = build(call_graph, ir, :vertex_1)

      assert result == call_graph

      assert sorted_vertices(call_graph) == [Module4, :vertex_1]
      assert sorted_edges(call_graph) == [{:vertex_1, Module4}]
    end

    test "atom type IR in __impl__/1 of a protocol implementation module", %{
      empty_call_graph: call_graph
    } do
      ir = %IR.AtomType{value: Module1}
      result = build(call_graph, ir, {String.Chars.URI, :__impl__, 1})

      assert result == call_graph
      assert vertices(call_graph) == []
      assert edges(call_graph) == []
    end

    test "atom type IR in __protocol__/1 of a protocol module", %{empty_call_graph: call_graph} do
      ir = %IR.AtomType{value: Module1}
      result = build(call_graph, ir, {String.Chars, :__protocol__, 1})

      assert result == call_graph
      assert vertices(call_graph) == []
      assert edges(call_graph) == []
    end

    test "atom type IR in impl_for/1 of a protocol module", %{empty_call_graph: call_graph} do
      ir = %IR.AtomType{value: Module1}
      result = build(call_graph, ir, {String.Chars, :impl_for, 1})

      assert result == call_graph
      assert vertices(call_graph) == []
      assert edges(call_graph) == []
    end

    test "atom type IR in impl_for!/1 of a protocol module", %{empty_call_graph: call_graph} do
      ir = %IR.AtomType{value: Module1}
      result = build(call_graph, ir, {String.Chars, :impl_for!, 1})

      assert result == call_graph
      assert vertices(call_graph) == []
      assert edges(call_graph) == []
    end

    test "atom type IR in struct_impl_for/1 of a protocol module", %{
      empty_call_graph: call_graph
    } do
      ir = %IR.AtomType{value: Module1}
      result = build(call_graph, ir, {String.Chars, :struct_impl_for, 1})

      assert result == call_graph
      assert vertices(call_graph) == []
      assert edges(call_graph) == []
    end

    test "atom type IR in __impl__/1 of a module that is not a protocol implementation", %{
      empty_call_graph: call_graph
    } do
      ir = %IR.AtomType{value: Module1}
      from_vertex = {Module5, :__impl__, 1}
      result = build(call_graph, ir, from_vertex)

      assert result == call_graph
      assert sorted_vertices(call_graph) == [Module1, from_vertex]
      assert sorted_edges(call_graph) == [{from_vertex, Module1}]
    end

    test "atom type IR in a protocol function that is not generated dispatch metadata", %{
      empty_call_graph: call_graph
    } do
      ir = %IR.AtomType{value: Module1}
      from_vertex = {String.Chars, :to_string, 1}
      result = build(call_graph, ir, from_vertex)

      assert result == call_graph
      assert sorted_vertices(call_graph) == [Module1, from_vertex]
      assert sorted_edges(call_graph) == [{from_vertex, Module1}]
    end

    test "atom type IR in impl_for/1 of a non-protocol module", %{empty_call_graph: call_graph} do
      ir = %IR.AtomType{value: Module1}
      from_vertex = {Module5, :impl_for, 1}
      result = build(call_graph, ir, from_vertex)

      assert result == call_graph
      assert sorted_vertices(call_graph) == [Module1, from_vertex]
      assert sorted_edges(call_graph) == [{from_vertex, Module1}]
    end

    test "function definition IR, with outbound vertices", %{empty_call_graph: call_graph} do
      ir = %IR.FunctionDefinition{
        name: :my_fun,
        arity: 2,
        visibility: :public,
        clause: %IR.FunctionClause{
          params: [%IR.Variable{name: :x}, %IR.Variable{name: :y}],
          guards: [%IR.AtomType{value: Module5}],
          body: %IR.Block{
            expressions: [
              %IR.AtomType{value: Module6},
              %IR.AtomType{value: Module7}
            ]
          }
        }
      }

      result = build(call_graph, ir, Module1)

      assert result == call_graph

      assert sorted_vertices(call_graph) == [
               Module5,
               Module6,
               Module7,
               {Module1, :my_fun, 2}
             ]

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun, 2}, Module5},
               {{Module1, :my_fun, 2}, Module6},
               {{Module1, :my_fun, 2}, Module7}
             ]
    end

    test "function definition IR, without outbound vertices", %{empty_call_graph: call_graph} do
      ir = %IR.FunctionDefinition{
        name: :my_fun,
        arity: 2,
        visibility: :public,
        clause: %IR.FunctionClause{
          params: [%IR.Variable{name: :x}, %IR.Variable{name: :y}],
          guards: [],
          body: %IR.Block{
            expressions: [
              %IR.AtomType{value: :ok}
            ]
          }
        }
      }

      result = build(call_graph, ir, Module1)

      assert result == call_graph

      assert sorted_vertices(call_graph) == [{Module1, :my_fun, 2}]
      assert sorted_edges(call_graph) == []
    end

    test "function definition IR, with a dynamic call", %{
      empty_call_graph: call_graph
    } do
      ir = %IR.FunctionDefinition{
        name: :my_fun,
        arity: 1,
        visibility: :public,
        clause: %IR.FunctionClause{
          params: [%IR.Variable{name: :module, version: 0}],
          guards: [],
          body: %IR.Block{
            expressions: [
              %IR.RemoteFunctionCall{
                module: %IR.Variable{name: :module, version: 0},
                function: :__changeset__,
                args: []
              }
            ]
          }
        }
      }

      build(call_graph, ir, Module1)

      site = {:dynamic_call, {Module1, :my_fun, 1}, :__changeset__, 0, {:param, 0}}

      assert sorted_vertices(call_graph) == [{Module1, :my_fun, 1}, site]
      assert sorted_edges(call_graph) == [{{Module1, :my_fun, 1}, site}]
    end

    test "function definition IR, with an indirect call", %{
      empty_call_graph: call_graph
    } do
      ir =
        fun_def_ir(%IR.RemoteFunctionCall{
          module: %IR.Variable{name: :module, version: 1},
          function: :build,
          args: [%IR.Variable{name: :x, version: 0}]
        })

      build(call_graph, ir, Module1)

      indirect_call =
        {:indirect_call, {Module1, :my_fun, 1}, {nil, :build, 1}, [{:param, 0}]}

      assert has_edge?(call_graph, {Module1, :my_fun, 1}, indirect_call)
    end

    test "function definition IR, with an anonymous function call", %{
      empty_call_graph: call_graph
    } do
      ir =
        fun_def_ir(%IR.AnonymousFunctionCall{
          function: %IR.Variable{name: :x, version: 0},
          args: [%IR.IntegerType{value: 1}]
        })

      build(call_graph, ir, Module1)

      assert sorted_edges(call_graph) == [{{Module1, :my_fun, 1}, callback_call_vertex()}]
    end

    test "function definition IR, with an anonymous function call in a closure", %{
      empty_call_graph: call_graph
    } do
      ir =
        fun_def_ir(%IR.AnonymousFunctionType{
          arity: 1,
          captured_function: nil,
          captured_module: nil,
          clauses: [
            %IR.FunctionClause{
              params: [%IR.Variable{name: :y, version: 1}],
              guards: [],
              body: %IR.Block{
                expressions: [
                  %IR.AnonymousFunctionCall{
                    function: %IR.Variable{name: :x, version: 0},
                    args: [%IR.Variable{name: :y, version: 1}]
                  }
                ]
              }
            }
          ]
        })

      build(call_graph, ir, Module1)

      assert sorted_edges(call_graph) == [{{Module1, :my_fun, 1}, callback_call_vertex()}]
    end

    test "function definition IR, with a remote call with args on a runtime module", %{
      empty_call_graph: call_graph
    } do
      ir =
        fun_def_ir(%IR.RemoteFunctionCall{
          module: %IR.Variable{name: :x, version: 0},
          function: :run,
          args: [%IR.Variable{name: :x, version: 0}]
        })

      build(call_graph, ir, Module1)

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun, 1}, callback_call_vertex()},
               {{Module1, :my_fun, 1},
                {:indirect_call, {Module1, :my_fun, 1}, {nil, :run, 1}, [{:param, 0}]}}
             ]
    end

    test "function definition IR, with a remote call with only literal args on a runtime module",
         %{empty_call_graph: call_graph} do
      ir =
        fun_def_ir(%IR.RemoteFunctionCall{
          module: %IR.Variable{name: :x, version: 0},
          function: :__schema__,
          args: [
            %IR.AtomType{value: :type},
            %IR.IntegerType{value: 1},
            %IR.FloatType{value: 1.0},
            %IR.StringType{value: "abc"}
          ]
        })

      build(call_graph, ir, Module1)

      refute has_edge?(call_graph, {Module1, :my_fun, 1}, callback_call_vertex())
    end

    test "function definition IR, with a call that can need option code", %{
      empty_call_graph: call_graph
    } do
      ir = fun_def_ir(format_call_ir(%IR.Variable{name: :x, version: 0}))

      build(call_graph, ir, Module1)

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun, 1}, option_vertex(:pretty_print)},
               {{Module1, :my_fun, 1}, {:io_lib, :format, 2}}
             ]
    end

    test "function definition IR, with a call that needs no option code", %{
      empty_call_graph: call_graph
    } do
      ir = fun_def_ir(format_call_ir(%IR.StringType{value: "~s"}))

      build(call_graph, ir, Module1)

      assert sorted_edges(call_graph) == [{{Module1, :my_fun, 1}, {:io_lib, :format, 2}}]
    end

    test "function definition IR, with gated calls", %{empty_call_graph: call_graph} do
      from = {:io_lib_format, :print, 12}
      to = {:io_lib_pretty, :print, 2}
      gated_call = gated_call_vertex(:pretty_print, from, to)

      args = List.duplicate(%IR.IntegerType{value: 0}, 2)

      remote_call = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :io_lib_pretty},
        function: :print,
        args: args
      }

      applied_call = fn function ->
        %IR.RemoteFunctionCall{
          module: %IR.AtomType{value: :erlang},
          function: function,
          args: [
            %IR.AtomType{value: :io_lib_pretty},
            %IR.AtomType{value: :print},
            %IR.ListType{data: args}
          ]
        }
      end

      made_fun = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :make_fun,
        args: [
          %IR.AtomType{value: :io_lib_pretty},
          %IR.AtomType{value: :print},
          %IR.IntegerType{value: 2}
        ]
      }

      for ir <- [remote_call, applied_call.(:apply), applied_call.(:spawn), made_fun] do
        graph =
          call_graph
          |> clone()
          |> build(ir, from)

        assert has_edge?(graph, from, gated_call)
        assert has_edge?(graph, gated_call, to)
        refute has_edge?(graph, from, to)
      end
    end

    test "function definition IR, with a call of a gated function in another function", %{
      empty_call_graph: call_graph
    } do
      ir = reach_callee_ir({:io_lib_pretty, :print, 2})
      build(call_graph, ir, {Module1, :my_fun, 1})

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun, 1}, {:io_lib_pretty, :print, 2}}
             ]
    end

    test "function definition IR, with a call that can need option code in a closure in an arg",
         %{
           empty_call_graph: call_graph
         } do
      closure = %IR.AnonymousFunctionType{
        arity: 1,
        captured_function: :format,
        captured_module: :io_lib,
        clauses: [
          %IR.FunctionClause{
            params: [%IR.Variable{name: :y, version: 1}],
            guards: [],
            body: %IR.Block{
              expressions: [format_call_ir(%IR.Variable{name: :y, version: 1})]
            }
          }
        ]
      }

      ir =
        fun_def_ir(%IR.LocalFunctionCall{
          function: :run,
          args: [%IR.TupleType{data: [closure]}]
        })

      build(call_graph, ir, Module1)

      assert option_edges(call_graph) == [{{Module1, :my_fun, 1}, option_vertex(:pretty_print)}]
    end

    test "function definition IR, with written-out apply/3 and spawn/3 calls of a guarded function",
         %{empty_call_graph: call_graph} do
      for {caller, name, format} <- [
            {:apply_light, :apply, "~s"},
            {:apply_heavy, :apply, "~p"},
            {:spawn_light, :spawn, "~s"},
            {:spawn_heavy, :spawn, "~p"}
          ] do
        ir =
          fun_def_ir(caller, %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: :erlang},
            function: name,
            args: [
              %IR.AtomType{value: :io_lib},
              %IR.AtomType{value: :format},
              %IR.ListType{data: [%IR.StringType{value: format}, %IR.ListType{data: []}]}
            ]
          })

        build(call_graph, ir, Module1)
      end

      assert option_edges(call_graph) == [
               {{Module1, :apply_heavy, 1}, option_vertex(:pretty_print)},
               {{Module1, :spawn_heavy, 1}, option_vertex(:pretty_print)}
             ]
    end

    test "function definition IR, with written-out Registry.dispatch/3 calls of a guarded function",
         %{empty_call_graph: call_graph} do
      for {caller, format} <- [dispatch_light: "~s", dispatch_heavy: "~p"] do
        ir =
          fun_def_ir(caller, %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: Registry},
            function: :dispatch,
            args: [
              %IR.AtomType{value: MyRegistry},
              %IR.AtomType{value: :my_key},
              %IR.TupleType{
                data: [
                  %IR.AtomType{value: :io},
                  %IR.AtomType{value: :format},
                  %IR.ListType{data: [%IR.StringType{value: format}, %IR.ListType{data: []}]}
                ]
              }
            ]
          })

        build(call_graph, ir, Module1)
      end

      # The registered entries come first, so the format is the second arg of io:format/3.
      assert has_edge?(call_graph, {Module1, :dispatch_light, 1}, {:io, :format, 3})

      assert option_edges(call_graph) == [
               {{Module1, :dispatch_heavy, 1}, option_vertex(:pretty_print)}
             ]
    end

    test "function definition IR, with calls of a guarded function run by a function that another one runs",
         %{empty_call_graph: call_graph} do
      for {caller, format} <- [task_light: "~s", task_heavy: "~p"] do
        code = "Task.start(:timer, :tc, [:io, :format, [\"#{format}\", []]])"
        build(call_graph, fun_def_ir(caller, IR.for_code(code, %Context{})), Module1)
      end

      assert has_edge?(call_graph, {Module1, :task_light, 1}, {:io, :format, 2})

      assert option_edges(call_graph) == [
               {{Module1, :task_heavy, 1}, option_vertex(:pretty_print)}
             ]
    end

    test "function definition IR, with a call of a guarded function by its name", %{
      empty_call_graph: call_graph
    } do
      ir =
        fun_def_ir(%IR.RemoteFunctionCall{
          module: %IR.Variable{name: :x, version: 0},
          function: :format,
          args: [%IR.Variable{name: :x, version: 0}, %IR.ListType{data: []}]
        })

      build(call_graph, ir, Module1)

      assert option_edges(call_graph) == [
               {{Module1, :my_fun, 1}, option_by_name_vertex(:pretty_print)}
             ]
    end

    # The call doesn't show the name, but the function's definition holds it.
    test "function definition IR, with an apply/3 of a function name held by a variable", %{
      empty_call_graph: call_graph
    } do
      ir =
        fun_def_ir(%IR.Block{
          expressions: [
            %IR.MatchOperator{
              left: %IR.Variable{name: :name, version: 1},
              right: %IR.AtomType{value: :format}
            },
            %IR.RemoteFunctionCall{
              module: %IR.AtomType{value: :erlang},
              function: :apply,
              args: [
                %IR.Variable{name: :x, version: 0},
                %IR.Variable{name: :name, version: 1},
                %IR.ListType{
                  data: [%IR.Variable{name: :x, version: 0}, %IR.ListType{data: []}]
                }
              ]
            }
          ]
        })

      build(call_graph, ir, Module1)

      assert option_edges(call_graph) == [
               {{Module1, :my_fun, 1}, option_by_name_vertex(:pretty_print)}
             ]
    end

    test "function definition IR, with a rule's module as a value", %{
      empty_call_graph: call_graph
    } do
      ir = fun_def_ir(%IR.MapType{data: [{%IR.AtomType{value: :a}, %IR.AtomType{value: :io}}]})

      build(call_graph, ir, Module1)

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun, 1}, option_by_name_vertex(:pretty_print)}
             ]
    end

    test "tuple type IR, which is an exported regex pattern", %{empty_call_graph: call_graph} do
      ir = %IR.TupleType{
        data: [
          %IR.AtomType{value: :re_exported_pattern},
          %IR.StringType{value: "header"},
          %IR.StringType{value: "abc"},
          %IR.ListType{data: [%IR.AtomType{value: Module1}]},
          %IR.StringType{value: "compiled"}
        ]
      }

      assert build(call_graph, ir, :vertex_1) == call_graph

      assert sorted_edges(call_graph) == [
               {:vertex_1, Module1},
               {:vertex_1, {:re, :import, 1}}
             ]
    end

    test "function definition IR, with a remote call without args on a runtime module", %{
      empty_call_graph: call_graph
    } do
      ir =
        fun_def_ir(%IR.RemoteFunctionCall{
          module: %IR.Variable{name: :x, version: 0},
          function: :run,
          args: []
        })

      build(call_graph, ir, Module1)

      assert sorted_edges(call_graph) == []
    end

    test "function definition IR, with a remote call on a named module", %{
      empty_call_graph: call_graph
    } do
      ir =
        fun_def_ir(%IR.RemoteFunctionCall{
          module: %IR.AtomType{value: Module5},
          function: :run,
          args: [%IR.Variable{name: :x, version: 0}]
        })

      build(call_graph, ir, Module1)

      assert sorted_edges(call_graph) == [{{Module1, :my_fun, 1}, {Module5, :run, 1}}]
    end

    test "function definition IR, with an apply/3 of a runtime module", %{
      empty_call_graph: call_graph
    } do
      ir =
        fun_def_ir(%IR.RemoteFunctionCall{
          module: %IR.AtomType{value: :erlang},
          function: :apply,
          args: [
            %IR.Variable{name: :x, version: 0},
            %IR.AtomType{value: :run},
            %IR.ListType{data: [%IR.Variable{name: :x, version: 0}]}
          ]
        })

      build(call_graph, ir, Module1)

      assert has_edge?(call_graph, {Module1, :my_fun, 1}, callback_call_vertex())
    end

    test "function definition IR, with an apply/3 of a runtime module and literal args", %{
      empty_call_graph: call_graph
    } do
      ir =
        fun_def_ir(%IR.RemoteFunctionCall{
          module: %IR.AtomType{value: :erlang},
          function: :apply,
          args: [
            %IR.Variable{name: :x, version: 0},
            %IR.AtomType{value: :run},
            %IR.ListType{data: [%IR.IntegerType{value: 1}]}
          ]
        })

      build(call_graph, ir, Module1)

      refute has_edge?(call_graph, {Module1, :my_fun, 1}, callback_call_vertex())
    end

    test "function definition IR, with an apply/3 of runtime args", %{
      empty_call_graph: call_graph
    } do
      ir =
        fun_def_ir(%IR.RemoteFunctionCall{
          module: %IR.AtomType{value: :erlang},
          function: :apply,
          args: [
            %IR.AtomType{value: Module5},
            %IR.AtomType{value: :run},
            %IR.Variable{name: :x, version: 0}
          ]
        })

      build(call_graph, ir, Module1)

      assert has_edge?(call_graph, {Module1, :my_fun, 1}, callback_call_vertex())
    end

    test "function definition IR, with an apply/3 of an empty arg list", %{
      empty_call_graph: call_graph
    } do
      ir =
        fun_def_ir(%IR.RemoteFunctionCall{
          module: %IR.AtomType{value: :erlang},
          function: :apply,
          args: [
            %IR.Variable{name: :x, version: 0},
            %IR.AtomType{value: :run},
            %IR.ListType{data: []}
          ]
        })

      build(call_graph, ir, Module1)

      refute has_edge?(call_graph, {Module1, :my_fun, 1}, callback_call_vertex())
    end

    test "function definition IR, with an apply/3 that names the module, function and args", %{
      empty_call_graph: call_graph
    } do
      ir =
        fun_def_ir(%IR.RemoteFunctionCall{
          module: %IR.AtomType{value: :erlang},
          function: :apply,
          args: [
            %IR.AtomType{value: Module5},
            %IR.AtomType{value: :run},
            %IR.ListType{data: [%IR.Variable{name: :x, version: 0}]}
          ]
        })

      build(call_graph, ir, Module1)

      assert sorted_edges(call_graph) == [{{Module1, :my_fun, 1}, {Module5, :run, 1}}]
    end

    test "function definition IR, protocol dispatch adds no callback call edge", %{
      empty_call_graph: call_graph
    } do
      build(call_graph, IR.for_module(String.Chars))

      refute has_edge?(call_graph, {String.Chars, :to_string, 1}, callback_call_vertex())
    end

    test "function definition IR, protocol dispatch adds no indirect call", %{
      empty_call_graph: call_graph
    } do
      module_def = IR.for_module(Protocol1)

      assert Enum.any?(module_def.body.expressions, fn
               %IR.FunctionDefinition{clause: clause} ->
                 DynamicCallSites.list_indirect_calls(clause) != []

               _expression ->
                 false
             end)

      build(call_graph, module_def)

      assert indirect_calls(call_graph) == []
    end

    test "list", %{empty_call_graph: call_graph} do
      list = [%IR.AtomType{value: Module1}, %IR.AtomType{value: Module5}]
      result = build(call_graph, list, :vertex_1)

      assert result == call_graph

      assert sorted_vertices(call_graph) == [Module1, Module5, :vertex_1]

      assert sorted_edges(call_graph) == [
               {:vertex_1, Module1},
               {:vertex_1, Module5}
             ]
    end

    test "local function call IR", %{empty_call_graph: call_graph} do
      ir = %IR.LocalFunctionCall{
        function: :my_fun_2,
        args: [
          %IR.AtomType{value: Module5},
          %IR.AtomType{value: Module6},
          %IR.AtomType{value: Module7}
        ]
      }

      result = build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert result == call_graph

      assert sorted_vertices(call_graph) == [
               Module5,
               Module6,
               Module7,
               {Module1, :my_fun_1, 4},
               {Module1, :my_fun_2, 3}
             ]

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, Module5},
               {{Module1, :my_fun_1, 4}, Module6},
               {{Module1, :my_fun_1, 4}, Module7},
               {{Module1, :my_fun_1, 4}, {Module1, :my_fun_2, 3}}
             ]
    end

    test "map", %{empty_call_graph: call_graph} do
      map = %{
        %IR.AtomType{value: Module1} => %IR.AtomType{value: Module5},
        %IR.AtomType{value: Module6} => %IR.AtomType{value: Module7}
      }

      result = build(call_graph, map, :vertex_1)

      assert result == call_graph

      assert sorted_vertices(call_graph) == [Module1, Module5, Module6, Module7, :vertex_1]

      assert sorted_edges(call_graph) == [
               {:vertex_1, Module1},
               {:vertex_1, Module5},
               {:vertex_1, Module6},
               {:vertex_1, Module7}
             ]
    end

    test "module definition IR, regular module", %{empty_call_graph: call_graph} do
      ir = %IR.ModuleDefinition{
        module: %IR.AtomType{value: Module1},
        body: %IR.Block{
          expressions: [
            %IR.AtomType{value: Module5},
            %IR.AtomType{value: Module6}
          ]
        }
      }

      result = build(call_graph, ir)

      assert result == call_graph

      assert sorted_vertices(call_graph) == [
               Module1,
               Module5,
               Module6
             ]

      assert sorted_edges(call_graph) == [
               {Module1, Module5},
               {Module1, Module6}
             ]
    end

    test "module definition IR, page module adds page-specific edges", %{
      empty_call_graph: call_graph
    } do
      module_2_ir = IR.for_module(Module2)
      result = build(call_graph, module_2_ir)

      assert result == call_graph

      assert has_vertex?(call_graph, {Module2, :__params__, 0})
      assert has_vertex?(call_graph, {Module2, :__route__, 0})

      assert has_edge?(call_graph, Module2, {Module2, :__params__, 0})
      assert has_edge?(call_graph, Module2, {Module2, :__route__, 0})
    end

    test "module definition IR, error page module gets no route edge" do
      error_page = Hologram.Test.Fixtures.Compiler.CallGraph.NoSuchErrorPage
      module_info = %{page?: true, error_statuses: [404]}
      module_info_plt = PLT.put(PLT.start(), error_page, module_info)
      call_graph = start(module_info_plt: module_info_plt)

      ir = %IR.ModuleDefinition{
        module: %IR.AtomType{value: error_page},
        body: %IR.Block{expressions: []}
      }

      build(call_graph, ir)

      assert has_edge?(call_graph, error_page, {error_page, :__params__, 0})
      refute has_vertex?(call_graph, {error_page, :__route__, 0})
    end

    test "module definition IR, component module adds component-specific edges", %{
      empty_call_graph: call_graph
    } do
      module_4_ir = IR.for_module(Module4)
      result = build(call_graph, module_4_ir)

      assert result == call_graph

      assert has_vertex?(call_graph, {Module4, :__derived__, 0})
      assert has_vertex?(call_graph, {Module4, :__props__, 0})
      assert has_vertex?(call_graph, {Module4, :__state__, 0})
      assert has_vertex?(call_graph, {Module4, :action, 3})
      assert has_vertex?(call_graph, {Module4, :init, 2})
      assert has_vertex?(call_graph, {Module4, :template, 0})

      assert has_edge?(call_graph, Module4, {Module4, :__derived__, 0})
      assert has_edge?(call_graph, Module4, {Module4, :__props__, 0})
      assert has_edge?(call_graph, Module4, {Module4, :__state__, 0})
      assert has_edge?(call_graph, Module4, {Module4, :action, 3})
      assert has_edge?(call_graph, Module4, {Module4, :init, 2})
      assert has_edge?(call_graph, Module4, {Module4, :template, 0})
    end

    test "module definition IR, component module's derived field reflection reaches each field's function",
         %{empty_call_graph: call_graph} do
      module_ir = IR.for_module(ComponentModule36)

      build(call_graph, module_ir)

      assert has_edge?(
               call_graph,
               {ComponentModule36, :__derived__, 0},
               {ComponentModule36, :__derived_full_name__, 2}
             )
    end

    test "module definition IR, struct module adds struct-specific edges", %{
      empty_call_graph: call_graph
    } do
      module_25_ir = IR.for_module(Module25)
      result = build(call_graph, module_25_ir)

      assert result == call_graph

      assert has_vertex?(call_graph, {Module25, :__struct__, 0})
      assert has_vertex?(call_graph, {Module25, :__struct__, 1})

      assert has_edge?(call_graph, Module25, {Module25, :__struct__, 0})
      assert has_edge?(call_graph, Module25, {Module25, :__struct__, 1})
    end

    test "module definition IR, Ecto schema module adds Ecto schema-specific edges", %{
      empty_call_graph: call_graph
    } do
      module_21_ir = IR.for_module(Module21)
      result = build(call_graph, module_21_ir)

      assert result == call_graph

      assert has_vertex?(call_graph, {Module21, :__changeset__, 0})
      assert has_vertex?(call_graph, {Module21, :__schema__, 1})
      assert has_vertex?(call_graph, {Module21, :__schema__, 2})

      assert has_edge?(call_graph, Module21, {Module21, :__changeset__, 0})
      assert has_edge?(call_graph, Module21, {Module21, :__schema__, 1})
      assert has_edge?(call_graph, Module21, {Module21, :__schema__, 2})
    end

    test "module definition IR, exception module adds exception-specific edges", %{
      empty_call_graph: call_graph
    } do
      argument_error_ir = IR.for_module(ArgumentError)
      result = build(call_graph, argument_error_ir)

      assert result == call_graph

      assert has_vertex?(call_graph, {ArgumentError, :exception, 1})
      assert has_edge?(call_graph, ArgumentError, {ArgumentError, :exception, 1})

      assert has_vertex?(call_graph, {ArgumentError, :message, 1})
      assert has_edge?(call_graph, ArgumentError, {ArgumentError, :message, 1})
    end

    test "module definition IR, protocol module adds protocol-specific edges", %{
      empty_call_graph: call_graph
    } do
      string_chars_ir = IR.for_module(String.Chars)
      result = build(call_graph, string_chars_ir)

      assert result == call_graph

      from_vertex = {String.Chars, :to_string, 1}

      assert has_edge?(call_graph, from_vertex, {String.Chars.Atom, :__impl__, 1})
      assert has_edge?(call_graph, from_vertex, {String.Chars.Atom, :to_string, 1})

      assert has_edge?(
               call_graph,
               from_vertex,
               {StringCharsModule12, :__impl__, 1}
             )

      assert has_edge?(
               call_graph,
               from_vertex,
               {StringCharsModule12, :to_string, 1}
             )
    end

    test "module definition IR, protocol module adds the edge to the function Protocol.UndefinedError's message calls",
         %{empty_call_graph: call_graph} do
      build(call_graph, IR.for_module(Protocol1))

      assert has_edge?(call_graph, {Protocol1, :impl_for!, 1}, {Protocol1, :__protocol__, 1})
    end

    test "module definition IR, protocol module takes its function list from the PLT" do
      {:ok, info} = PLT.get(module_info_plt_fixture(), String.Chars)

      module_info_plt = PLT.clone(module_info_plt_fixture())

      PLT.put(module_info_plt, String.Chars, %{
        info
        | protocol_functions: [fake_fun: 7]
      })

      call_graph = start(module_info_plt: module_info_plt)
      build(call_graph, IR.for_module(String.Chars))

      assert has_edge?(
               call_graph,
               {String.Chars, :fake_fun, 7},
               {String.Chars.Atom, :__impl__, 1}
             )

      refute has_edge?(
               call_graph,
               {String.Chars, :to_string, 1},
               {String.Chars.Atom, :__impl__, 1}
             )
    end

    test "module definition IR, protocol module takes its implementations from the PLT" do
      impl = Hologram.Test.Fixtures.Compiler.CallGraph.NoSuchImpl
      module_info_plt = PLT.clone(module_info_plt_fixture())

      PLT.put(module_info_plt, impl, %{
        protocol_implementation?: true,
        implementation_for: Integer,
        implemented_protocol: String.Chars
      })

      call_graph = start(module_info_plt: module_info_plt)
      build(call_graph, IR.for_module(String.Chars))

      assert has_edge?(call_graph, {String.Chars, :to_string, 1}, {impl, :__impl__, 1})
      assert has_edge?(call_graph, {String.Chars, :to_string, 1}, {impl, :to_string, 1})
    end

    test "module definition IR, protocol module skips an implementation the PLT does not hold" do
      module_info_plt = PLT.clone(module_info_plt_fixture())
      PLT.delete(module_info_plt, StringCharsModule12)

      call_graph = start(module_info_plt: module_info_plt)
      build(call_graph, IR.for_module(String.Chars))

      refute has_edge?(
               call_graph,
               {String.Chars, :to_string, 1},
               {StringCharsModule12, :__impl__, 1}
             )

      assert has_edge?(
               call_graph,
               {String.Chars, :to_string, 1},
               {String.Chars.Atom, :__impl__, 1}
             )
    end

    test "remote function call IR, module field as an atom", %{empty_call_graph: call_graph} do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: Module5},
        function: :my_fun_2,
        args: [
          %IR.AtomType{value: Module6},
          %IR.AtomType{value: Module7},
          %IR.AtomType{value: Module8}
        ]
      }

      result = build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert result == call_graph

      assert sorted_vertices(call_graph) == [
               Module6,
               Module7,
               Module8,
               {Module1, :my_fun_1, 4},
               {Module5, :my_fun_2, 3}
             ]

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, Module6},
               {{Module1, :my_fun_1, 4}, Module7},
               {{Module1, :my_fun_1, 4}, Module8},
               {{Module1, :my_fun_1, 4}, {Module5, :my_fun_2, 3}}
             ]
    end

    test "remote function call IR, module field is a variable", %{empty_call_graph: call_graph} do
      ir = %IR.RemoteFunctionCall{
        module: %IR.Variable{name: :my_var},
        function: :my_fun_2,
        args: [
          %IR.AtomType{value: Module6},
          %IR.AtomType{value: Module7},
          %IR.AtomType{value: Module8}
        ]
      }

      result = build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert result == call_graph

      assert sorted_vertices(call_graph) == [
               Module6,
               Module7,
               Module8,
               {Module1, :my_fun_1, 4}
             ]

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, Module6},
               {{Module1, :my_fun_1, 4}, Module7},
               {{Module1, :my_fun_1, 4}, Module8}
             ]
    end

    # :erlang.apply/3 is not added to the call graph because the encoder
    # translates it to Interpreter.callNamedFunction() (asyncCallNamedFunction() in waiting code)
    # instead of Erlang["apply/3"]().
    test "remote function call using Kernel.apply/3, module and function fields are both atoms",
         %{
           empty_call_graph: call_graph
         } do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :apply,
        args: [
          %IR.AtomType{value: DateTime},
          %IR.AtomType{value: :utc_now},
          %IR.ListType{
            data: [%IR.AtomType{value: Calendar.ISO}]
          }
        ]
      }

      result = build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert result == call_graph

      assert sorted_vertices(call_graph) == [
               Calendar.ISO,
               {DateTime, :utc_now, 1},
               {Module1, :my_fun_1, 4}
             ]

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, Calendar.ISO},
               {{Module1, :my_fun_1, 4}, {DateTime, :utc_now, 1}}
             ]
    end

    # :erlang.apply/3 is not added to the call graph because the encoder
    # translates it to Interpreter.callNamedFunction() (asyncCallNamedFunction() in waiting code)
    # instead of Erlang["apply/3"]().
    test "remote function call using Kernel.apply/3, module field is an atom, function field is not an atom",
         %{
           empty_call_graph: call_graph
         } do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :apply,
        args: [
          %IR.AtomType{value: DateTime},
          %IR.Variable{name: :my_fun},
          %IR.ListType{
            data: [%IR.AtomType{value: Calendar.ISO}]
          }
        ]
      }

      result = build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert result == call_graph

      assert sorted_vertices(call_graph) == [
               Calendar.ISO,
               DateTime,
               {Module1, :my_fun_1, 4}
             ]

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, Calendar.ISO},
               {{Module1, :my_fun_1, 4}, DateTime}
             ]
    end

    # :erlang.apply/3 is not added to the call graph because the encoder
    # translates it to Interpreter.callNamedFunction() (asyncCallNamedFunction() in waiting code)
    # instead of Erlang["apply/3"]().
    test "remote function call using Kernel.apply/3, module field is not an atom, function field is an atom",
         %{
           empty_call_graph: call_graph
         } do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :apply,
        args: [
          %IR.Variable{name: :module},
          %IR.AtomType{value: :utc_now},
          %IR.ListType{
            data: [%IR.AtomType{value: Calendar.ISO}]
          }
        ]
      }

      result = build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert result == call_graph

      assert sorted_vertices(call_graph) == [
               Calendar.ISO,
               {Module1, :my_fun_1, 4}
             ]

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, Calendar.ISO}
             ]
    end

    # :erlang.apply/3 is not added to the call graph because the encoder
    # translates it to Interpreter.callNamedFunction() (asyncCallNamedFunction() in waiting code)
    # instead of Erlang["apply/3"]().
    test "remote function call using Kernel.apply/3, neither module nor function field is an atom",
         %{
           empty_call_graph: call_graph
         } do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :apply,
        args: [
          %IR.Variable{name: :module},
          %IR.Variable{name: :my_fun},
          %IR.ListType{
            data: [%IR.AtomType{value: Calendar.ISO}]
          }
        ]
      }

      result = build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert result == call_graph

      assert sorted_vertices(call_graph) == [
               Calendar.ISO,
               {Module1, :my_fun_1, 4}
             ]

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, Calendar.ISO}
             ]
    end

    test "remote function call using :erlang.andalso/2", %{empty_call_graph: call_graph} do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :andalso,
        args: [
          %IR.AtomType{value: Module6},
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: Module5},
            function: :my_fun_2,
            args: [%IR.AtomType{value: Module7}]
          }
        ]
      }

      result = build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert result == call_graph

      assert sorted_vertices(call_graph) == [
               Module6,
               Module7,
               {Module1, :my_fun_1, 4},
               {Module5, :my_fun_2, 1}
             ]

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, Module6},
               {{Module1, :my_fun_1, 4}, Module7},
               {{Module1, :my_fun_1, 4}, {Module5, :my_fun_2, 1}}
             ]
    end

    test "remote function call using :erlang.error/3, error_info with module key", %{
      empty_call_graph: call_graph
    } do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :error,
        args: [
          %IR.AtomType{value: :badarg},
          %IR.ListType{data: [%IR.AtomType{value: :a}]},
          %IR.ListType{
            data: [
              %IR.TupleType{
                data: [
                  %IR.AtomType{value: :error_info},
                  %IR.MapType{
                    data: [{%IR.AtomType{value: :module}, %IR.AtomType{value: Module2}}]
                  }
                ]
              }
            ]
          }
        ]
      }

      result = build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert result == call_graph

      assert sorted_vertices(call_graph) == [
               Module2,
               {Module1, :my_fun_1, 4},
               {Module2, :format_error, 2},
               {:erlang, :error, 3}
             ]

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, Module2},
               {{Module1, :my_fun_1, 4}, {Module2, :format_error, 2}},
               {{Module1, :my_fun_1, 4}, {:erlang, :error, 3}}
             ]
    end

    test "remote function call using :erlang.error/3, error_info with module and function keys",
         %{
           empty_call_graph: call_graph
         } do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :error,
        args: [
          %IR.AtomType{value: :badarg},
          %IR.ListType{data: [%IR.AtomType{value: :a}]},
          %IR.ListType{
            data: [
              %IR.TupleType{
                data: [
                  %IR.AtomType{value: :error_info},
                  %IR.MapType{
                    data: [
                      {%IR.AtomType{value: :module}, %IR.AtomType{value: Module2}},
                      {%IR.AtomType{value: :function}, %IR.AtomType{value: :my_format_error}}
                    ]
                  }
                ]
              }
            ]
          }
        ]
      }

      result = build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert result == call_graph

      assert sorted_vertices(call_graph) == [
               Module2,
               {Module1, :my_fun_1, 4},
               {Module2, :my_format_error, 2},
               {:erlang, :error, 3}
             ]

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, Module2},
               {{Module1, :my_fun_1, 4}, {Module2, :my_format_error, 2}},
               {{Module1, :my_fun_1, 4}, {:erlang, :error, 3}}
             ]
    end

    test "remote function call using :erlang.error/3, error_info without module key defaults to the enclosing module",
         %{
           empty_call_graph: call_graph
         } do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :error,
        args: [
          %IR.AtomType{value: :badarg},
          %IR.ListType{data: [%IR.AtomType{value: :a}]},
          %IR.ListType{
            data: [
              %IR.TupleType{
                data: [
                  %IR.AtomType{value: :error_info},
                  %IR.MapType{data: []}
                ]
              }
            ]
          }
        ]
      }

      result = build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert result == call_graph

      assert sorted_vertices(call_graph) == [
               {Module1, :format_error, 2},
               {Module1, :my_fun_1, 4},
               {:erlang, :error, 3}
             ]

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, {Module1, :format_error, 2}},
               {{Module1, :my_fun_1, 4}, {:erlang, :error, 3}}
             ]
    end

    test "remote function call using :erlang.error/3, error_info with a dynamic module value", %{
      empty_call_graph: call_graph
    } do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :error,
        args: [
          %IR.AtomType{value: :badarg},
          %IR.ListType{data: [%IR.AtomType{value: :a}]},
          %IR.ListType{
            data: [
              %IR.TupleType{
                data: [
                  %IR.AtomType{value: :error_info},
                  %IR.MapType{
                    data: [{%IR.AtomType{value: :module}, %IR.Variable{name: :module}}]
                  }
                ]
              }
            ]
          }
        ]
      }

      result = build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert result == call_graph

      assert sorted_vertices(call_graph) == [
               {Module1, :my_fun_1, 4},
               {:erlang, :error, 3}
             ]

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, {:erlang, :error, 3}}
             ]
    end

    test "remote function call using :erlang.error/3, options without error_info", %{
      empty_call_graph: call_graph
    } do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :error,
        args: [
          %IR.AtomType{value: :badarg},
          %IR.ListType{data: [%IR.AtomType{value: :a}]},
          %IR.ListType{
            data: [
              %IR.TupleType{
                data: [%IR.AtomType{value: :other_option}, %IR.AtomType{value: :abc}]
              }
            ]
          }
        ]
      }

      result = build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert result == call_graph

      assert sorted_vertices(call_graph) == [
               {Module1, :my_fun_1, 4},
               {:erlang, :error, 3}
             ]

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, {:erlang, :error, 3}}
             ]
    end

    test "remote function call using :erlang.error/3, dynamic options", %{
      empty_call_graph: call_graph
    } do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :error,
        args: [
          %IR.AtomType{value: :badarg},
          %IR.ListType{data: [%IR.AtomType{value: :a}]},
          %IR.Variable{name: :options}
        ]
      }

      result = build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert result == call_graph

      assert sorted_vertices(call_graph) == [
               {Module1, :my_fun_1, 4},
               {:erlang, :error, 3}
             ]

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, {:erlang, :error, 3}}
             ]
    end

    test "remote function call using :erlang.orelse/2", %{empty_call_graph: call_graph} do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :orelse,
        args: [
          %IR.AtomType{value: Module6},
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: Module5},
            function: :my_fun_2,
            args: [%IR.AtomType{value: Module7}]
          }
        ]
      }

      result = build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert result == call_graph

      assert sorted_vertices(call_graph) == [
               Module6,
               Module7,
               {Module1, :my_fun_1, 4},
               {Module5, :my_fun_2, 1}
             ]

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, Module6},
               {{Module1, :my_fun_1, 4}, Module7},
               {{Module1, :my_fun_1, 4}, {Module5, :my_fun_2, 1}}
             ]
    end

    test "remote function call using :erlang.spawn/3, args field is not a list", %{
      empty_call_graph: call_graph
    } do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :spawn,
        args: [
          %IR.AtomType{value: DateTime},
          %IR.AtomType{value: :utc_now},
          %IR.Variable{name: :my_args}
        ]
      }

      result = build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert result == call_graph

      assert sorted_vertices(call_graph) == [
               DateTime,
               {Module1, :my_fun_1, 4},
               {:erlang, :spawn, 3}
             ]

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, DateTime},
               {{Module1, :my_fun_1, 4}, {:erlang, :spawn, 3}}
             ]
    end

    test "remote function call using :erlang.spawn/3, function field is not an atom", %{
      empty_call_graph: call_graph
    } do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :spawn,
        args: [
          %IR.AtomType{value: DateTime},
          %IR.Variable{name: :my_fun},
          %IR.ListType{data: [%IR.AtomType{value: Calendar.ISO}]}
        ]
      }

      result = build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert result == call_graph

      assert sorted_vertices(call_graph) == [
               Calendar.ISO,
               DateTime,
               {Module1, :my_fun_1, 4},
               {:erlang, :spawn, 3}
             ]

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, Calendar.ISO},
               {{Module1, :my_fun_1, 4}, DateTime},
               {{Module1, :my_fun_1, 4}, {:erlang, :spawn, 3}}
             ]
    end

    test "remote function call using :erlang.spawn/3, module field is not an atom", %{
      empty_call_graph: call_graph
    } do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :spawn,
        args: [
          %IR.Variable{name: :module},
          %IR.AtomType{value: :utc_now},
          %IR.ListType{data: [%IR.AtomType{value: Calendar.ISO}]}
        ]
      }

      result = build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert result == call_graph

      assert sorted_vertices(call_graph) == [
               Calendar.ISO,
               {Module1, :my_fun_1, 4},
               {:erlang, :spawn, 3}
             ]

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, Calendar.ISO},
               {{Module1, :my_fun_1, 4}, {:erlang, :spawn, 3}}
             ]
    end

    test "remote function call using :erlang.spawn/3, module, function and args are all spelled out",
         %{
           empty_call_graph: call_graph
         } do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :spawn,
        args: [
          %IR.AtomType{value: DateTime},
          %IR.AtomType{value: :utc_now},
          %IR.ListType{data: [%IR.AtomType{value: Calendar.ISO}]}
        ]
      }

      result = build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert result == call_graph

      assert sorted_vertices(call_graph) == [
               Calendar.ISO,
               {DateTime, :utc_now, 1},
               {Module1, :my_fun_1, 4},
               {:erlang, :spawn, 3}
             ]

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, Calendar.ISO},
               {{Module1, :my_fun_1, 4}, {DateTime, :utc_now, 1}},
               {{Module1, :my_fun_1, 4}, {:erlang, :spawn, 3}}
             ]
    end

    test "remote function call using each function that runs the one its args name, all spelled out",
         %{empty_call_graph: call_graph} do
      module = %IR.AtomType{value: DateTime}
      function = %IR.AtomType{value: :utc_now}
      args = %IR.ListType{data: [%IR.Variable{name: :x}]}
      other = %IR.Variable{name: :other}

      module_first = [
        {:erlang, [hibernate: 3, spawn: 3, spawn_link: 3, spawn_monitor: 3, spawn_opt: 4]},
        {:erlang, [spawn_request: 3, spawn_request: 4]},
        {:net, [broadcast: 3]},
        {:pool, [pspawn: 3, pspawn_link: 3]},
        {:proc_lib, [hibernate: 3, spawn: 3, spawn_link: 3, spawn_opt: 4]},
        {:proc_lib, [start: 3, start: 4, start: 5, start_link: 3, start_link: 4, start_link: 5]},
        {:proc_lib, [start_monitor: 3, start_monitor: 4, start_monitor: 5]},
        {:rpc, [eval_everywhere: 3, multicall: 3, multicall: 4]},
        {:timer, [tc: 3, tc: 4]},
        {Agent, [start: 3, start: 4, start_link: 3, start_link: 4]},
        {Kernel, [apply: 3, spawn: 3, spawn_link: 3, spawn_monitor: 3]},
        {Process, [hibernate: 3, spawn: 4]},
        {Task, [async: 3, start: 3, start_link: 3]}
      ]

      module_second = [
        {:erlang, [spawn: 4, spawn_link: 4, spawn_monitor: 4, spawn_opt: 5]},
        {:erlang, [spawn_request: 4, spawn_request: 5]},
        {:erpc, [call: 4, call: 5, cast: 4, multicall: 4, multicall: 5, multicast: 4]},
        {:erpc, [send_request: 4, send_request: 6]},
        {:net, [call: 4, cast: 4]},
        {:proc_lib, [spawn: 4, spawn_link: 4, spawn_opt: 5]},
        {:rpc, [async_call: 4, block_call: 4, block_call: 5, call: 4, call: 5, cast: 4]},
        {:rpc, [eval_everywhere: 4, multicall: 4, multicall: 5]},
        {:timer, [apply_after: 4, apply_interval: 4, apply_repeatedly: 4]},
        {Node, [spawn: 4, spawn: 5, spawn_link: 4, spawn_monitor: 4]},
        {Task.Supervisor, [async: 4, async: 5, async_nolink: 4, async_nolink: 5]},
        {Task.Supervisor, [start_child: 4, start_child: 5]}
      ]

      # These put an argument in front of the given ones.
      module_second_with_front_arg = [
        {Agent, [cast: 4, get: 4, get: 5, get_and_update: 4, get_and_update: 5]},
        {Agent, [update: 4, update: 5]},
        {Task, [async_stream: 4, async_stream: 5]}
      ]

      module_third_with_front_arg = [
        {Task.Supervisor, [async_stream: 5, async_stream: 6]},
        {Task.Supervisor, [async_stream_nolink: 5, async_stream_nolink: 6]}
      ]

      calls =
        for {before, target_arity, groups} <- [
              {[], 1, module_first},
              {[other], 1, module_second},
              {[other], 2, module_second_with_front_arg},
              {[other, other], 2, module_third_with_front_arg}
            ],
            {runner_module, runners} <- groups,
            {runner_function, arity} <- runners do
          named = before ++ [module, function, args]
          rest = List.duplicate(other, arity - length(named))

          {{runner_module, runner_function, arity}, named ++ rest, target_arity}
        end

      mfa_tuple = %IR.TupleType{data: [module, function, args]}
      mf_tuple = %IR.TupleType{data: [module, function]}

      tuple_calls = [
        {{:rpc, :parallel_eval, 1}, [%IR.ListType{data: [mfa_tuple]}], 1},
        {{:rpc, :pmap, 3}, [mf_tuple, args, other], 2},
        {{Registry, :dispatch, 3}, [other, other, mfa_tuple], 2},
        {{Registry, :dispatch, 4}, [other, other, mfa_tuple, other], 2}
      ]

      all_calls = calls ++ tuple_calls

      tested_mfas =
        all_calls
        |> Enum.map(fn {mfa, _args, _target_arity} -> mfa end)
        |> Enum.uniq()
        |> Enum.sort()

      assert tested_mfas == MFARunners.functions()

      for {{runner_mfa, runner_args, target_arity}, index} <- Enum.with_index(all_calls) do
        {runner_module, runner_function, _arity} = runner_mfa

        ir = %IR.RemoteFunctionCall{
          module: %IR.AtomType{value: runner_module},
          function: runner_function,
          args: runner_args
        }

        from_vertex = {Module1, :my_fun, index}
        build(call_graph, ir, from_vertex)

        edges = for {^from_vertex, to_vertex} <- sorted_edges(call_graph), do: to_vertex

        assert edges == Enum.sort([{DateTime, :utc_now, target_arity}, runner_mfa])
      end
    end

    test "remote function call using a function of Agent, Task or proc_lib, all spelled out",
         %{empty_call_graph: call_graph} do
      module = %IR.AtomType{value: DateTime}
      function = %IR.AtomType{value: :my_fun}
      args = %IR.ListType{data: [%IR.AtomType{value: Calendar.ISO}]}
      x = %IR.AtomType{value: Module2}

      calls = [
        {:proc_lib, :spawn_link, [module, function, args], 1},
        {:proc_lib, :spawn_opt, [x, module, function, args, x], 1},
        {:proc_lib, :start_link, [module, function, args, x], 1},
        {Agent, :start_link, [module, function, args], 1},
        {Agent, :start_link, [module, function, args, x], 1},
        {Agent, :update, [x, module, function, args], 2},
        {Agent, :get, [x, module, function, args, x], 2},
        {Task, :async, [module, function, args], 1},
        {Task, :async_stream, [x, module, function, args], 2},
        {Task.Supervisor, :start_child, [x, module, function, args, x], 1},
        {Task.Supervisor, :async_stream, [x, x, module, function, args], 2}
      ]

      for {call, index} <- Enum.with_index(calls) do
        {runner_module, runner_function, runner_args, named_arity} = call

        ir = %IR.RemoteFunctionCall{
          module: %IR.AtomType{value: runner_module},
          function: runner_function,
          args: runner_args
        }

        from_vertex = {Module1, :my_fun, index}
        build(call_graph, ir, from_vertex)

        edges = for {^from_vertex, to_vertex} <- edges(call_graph), do: to_vertex

        other_arg_vertices = if x in runner_args, do: [Module2], else: []
        runner_vertex = {runner_module, runner_function, length(runner_args)}

        assert Enum.sort(edges) ==
                 Enum.sort([
                   Calendar.ISO,
                   {DateTime, :my_fun, named_arity},
                   runner_vertex | other_arg_vertices
                 ])
      end
    end

    test "remote function call using a function that runs another one the args name",
         %{empty_call_graph: call_graph} do
      calls = [
        {"Task.start(:timer, :tc, [DateTime, :my_fun, [Calendar.ISO]])",
         [{Task, :start, 3}, {:timer, :tc, 3}, {DateTime, :my_fun, 1}]},
        {"Task.start(:erlang, :apply, [DateTime, :my_fun, [Calendar.ISO]])",
         [{Task, :start, 3}, {:erlang, :apply, 3}, {DateTime, :my_fun, 1}]},
        {"Task.start(Registry, :dispatch, [x, y, {DateTime, :my_fun, [Calendar.ISO]}])",
         [{Task, :start, 3}, {Registry, :dispatch, 3}, {DateTime, :my_fun, 2}]},
        {":erlang.apply(:timer, :tc, [DateTime, :my_fun, [Calendar.ISO]])",
         [{:timer, :tc, 3}, {DateTime, :my_fun, 1}]}
      ]

      for {{code, vertices}, index} <- Enum.with_index(calls) do
        from_vertex = {Module1, :my_fun, index}
        build(call_graph, IR.for_code(code, %Context{}), from_vertex)

        edges = for {^from_vertex, to_vertex} <- edges(call_graph), do: to_vertex

        assert {code, Enum.sort(edges)} == {code, Enum.sort([Calendar.ISO | vertices])}
      end
    end

    test "remote function call using a function of Agent, args not spelled out",
         %{empty_call_graph: call_graph} do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: Agent},
        function: :update,
        args: [
          %IR.Variable{name: :agent},
          %IR.AtomType{value: DateTime},
          %IR.AtomType{value: :my_fun},
          %IR.Variable{name: :args}
        ]
      }

      build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, DateTime},
               {{Module1, :my_fun_1, 4}, {Agent, :update, 4}}
             ]
    end

    test "remote function call using Task.async/3, module, function and args are all spelled out",
         %{empty_call_graph: call_graph} do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: Task},
        function: :async,
        args: [
          %IR.AtomType{value: DateTime},
          %IR.AtomType{value: :utc_now},
          %IR.ListType{data: [%IR.AtomType{value: Calendar.ISO}]}
        ]
      }

      build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, Calendar.ISO},
               {{Module1, :my_fun_1, 4}, {DateTime, :utc_now, 1}},
               {{Module1, :my_fun_1, 4}, {Task, :async, 3}}
             ]
    end

    test "remote function call using Task.async/3, args field is not a list",
         %{empty_call_graph: call_graph} do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: Task},
        function: :async,
        args: [
          %IR.AtomType{value: DateTime},
          %IR.AtomType{value: :utc_now},
          %IR.Variable{name: :my_args}
        ]
      }

      build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, DateTime},
               {{Module1, :my_fun_1, 4}, {Task, :async, 3}}
             ]
    end

    test "remote function call using Agent.get/4, module, function and args are all spelled out",
         %{empty_call_graph: call_graph} do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: Agent},
        function: :get,
        args: [
          %IR.Variable{name: :agent},
          %IR.AtomType{value: DateTime},
          %IR.AtomType{value: :to_iso8601},
          %IR.ListType{data: [%IR.AtomType{value: :extended}]}
        ]
      }

      build(call_graph, ir, {Module1, :my_fun_1, 4})

      # The agent's state comes in front of the given args.
      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, {Agent, :get, 4}},
               {{Module1, :my_fun_1, 4}, {DateTime, :to_iso8601, 2}}
             ]
    end

    test "remote function call using Registry.dispatch/3, the third argument is not a tuple",
         %{empty_call_graph: call_graph} do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: Registry},
        function: :dispatch,
        args: [
          %IR.Variable{name: :registry},
          %IR.Variable{name: :key},
          %IR.AnonymousFunctionType{
            arity: 1,
            clauses: [
              %IR.FunctionClause{
                params: [%IR.Variable{name: :entries}],
                guards: [],
                body: %IR.Block{expressions: [%IR.AtomType{value: Calendar.ISO}]}
              }
            ]
          }
        ]
      }

      build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, Calendar.ISO},
               {{Module1, :my_fun_1, 4}, {Registry, :dispatch, 3}}
             ]
    end

    test "remote function call using :rpc.pmap/3, extra args are not a list",
         %{empty_call_graph: call_graph} do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :rpc},
        function: :pmap,
        args: [
          %IR.TupleType{data: [%IR.AtomType{value: DateTime}, %IR.AtomType{value: :to_iso8601}]},
          %IR.Variable{name: :my_args},
          %IR.Variable{name: :my_list}
        ]
      }

      build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, DateTime},
               {{Module1, :my_fun_1, 4}, {:rpc, :pmap, 3}}
             ]
    end

    test "remote function call using :rpc.parallel_eval/1, several tuples",
         %{empty_call_graph: call_graph} do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :rpc},
        function: :parallel_eval,
        args: [
          %IR.ListType{
            data: [
              %IR.TupleType{
                data: [
                  %IR.AtomType{value: DateTime},
                  %IR.AtomType{value: :utc_now},
                  %IR.ListType{data: [%IR.AtomType{value: Calendar.ISO}]}
                ]
              },
              %IR.TupleType{
                data: [
                  %IR.AtomType{value: Date},
                  %IR.AtomType{value: :utc_today},
                  %IR.ListType{data: []}
                ]
              },
              %IR.TupleType{
                data: [
                  %IR.AtomType{value: Time},
                  %IR.AtomType{value: :utc_now},
                  %IR.Variable{name: :my_args}
                ]
              }
            ]
          }
        ]
      }

      build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, Calendar.ISO},
               {{Module1, :my_fun_1, 4}, Time},
               {{Module1, :my_fun_1, 4}, {Date, :utc_today, 0}},
               {{Module1, :my_fun_1, 4}, {DateTime, :utc_now, 1}},
               {{Module1, :my_fun_1, 4}, {:rpc, :parallel_eval, 1}}
             ]
    end

    test "remote function call using :rpc.call/4 with node(), all spelled out",
         %{empty_call_graph: call_graph} do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :rpc},
        function: :call,
        args: [
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: :erlang},
            function: :node,
            args: []
          },
          %IR.AtomType{value: DateTime},
          %IR.AtomType{value: :utc_now},
          %IR.ListType{data: [%IR.AtomType{value: Calendar.ISO}]}
        ]
      }

      build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, Calendar.ISO},
               {{Module1, :my_fun_1, 4}, {DateTime, :utc_now, 1}},
               {{Module1, :my_fun_1, 4}, {:erlang, :node, 0}},
               {{Module1, :my_fun_1, 4}, {:rpc, :call, 4}}
             ]
    end

    test "remote function call using a spawn function with a node and options, all spelled out",
         %{empty_call_graph: call_graph} do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :spawn_opt,
        args: [
          %IR.RemoteFunctionCall{
            module: %IR.AtomType{value: :erlang},
            function: :node,
            args: []
          },
          %IR.AtomType{value: DateTime},
          %IR.AtomType{value: :utc_now},
          %IR.ListType{data: [%IR.AtomType{value: Calendar.ISO}]},
          %IR.ListType{data: [%IR.AtomType{value: Module2}]}
        ]
      }

      build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, Calendar.ISO},
               {{Module1, :my_fun_1, 4}, Module2},
               {{Module1, :my_fun_1, 4}, {DateTime, :utc_now, 1}},
               {{Module1, :my_fun_1, 4}, {:erlang, :node, 0}},
               {{Module1, :my_fun_1, 4}, {:erlang, :spawn_opt, 5}}
             ]
    end

    test "remote function call using :erlang.hibernate/3, module, function and args are all spelled out",
         %{empty_call_graph: call_graph} do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :hibernate,
        args: [
          %IR.AtomType{value: DateTime},
          %IR.AtomType{value: :utc_now},
          %IR.ListType{data: [%IR.AtomType{value: Calendar.ISO}]}
        ]
      }

      build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, Calendar.ISO},
               {{Module1, :my_fun_1, 4}, {DateTime, :utc_now, 1}},
               {{Module1, :my_fun_1, 4}, {:erlang, :hibernate, 3}}
             ]
    end

    test "remote function call using :erlang.make_fun/3, module, function and arity are all spelled out",
         %{empty_call_graph: call_graph} do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :make_fun,
        args: [
          %IR.AtomType{value: DateTime},
          %IR.AtomType{value: :utc_now},
          %IR.IntegerType{value: 1}
        ]
      }

      build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, {DateTime, :utc_now, 1}},
               {{Module1, :my_fun_1, 4}, {:erlang, :make_fun, 3}}
             ]
    end

    test "remote function call using :erlang.make_fun/3, arity field is not an integer",
         %{empty_call_graph: call_graph} do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :make_fun,
        args: [
          %IR.AtomType{value: DateTime},
          %IR.AtomType{value: :utc_now},
          %IR.Variable{name: :arity}
        ]
      }

      build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, DateTime},
               {{Module1, :my_fun_1, 4}, {:erlang, :make_fun, 3}}
             ]
    end

    test "remote function call using :erlang.make_fun/3, function field is not an atom",
         %{empty_call_graph: call_graph} do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :make_fun,
        args: [
          %IR.AtomType{value: DateTime},
          %IR.Variable{name: :function},
          %IR.IntegerType{value: 1}
        ]
      }

      build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, DateTime},
               {{Module1, :my_fun_1, 4}, {:erlang, :make_fun, 3}}
             ]
    end

    test "remote function call using :erlang.make_fun/3, module field is not an atom",
         %{empty_call_graph: call_graph} do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :make_fun,
        args: [
          %IR.Variable{name: :module},
          %IR.AtomType{value: :utc_now},
          %IR.IntegerType{value: 1}
        ]
      }

      build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, {:erlang, :make_fun, 3}}
             ]
    end

    test "remote function call using spawn_request/4 whose third argument is not spelled out",
         %{empty_call_graph: call_graph} do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: :erlang},
        function: :spawn_request,
        args: [
          %IR.AtomType{value: :nonode@nohost},
          %IR.AtomType{value: DateTime},
          %IR.Variable{name: :function},
          %IR.ListType{data: []}
        ]
      }

      build(call_graph, ir, {Module1, :my_fun_1, 4})

      assert sorted_edges(call_graph) == [
               {{Module1, :my_fun_1, 4}, DateTime},
               {{Module1, :my_fun_1, 4}, {:erlang, :spawn_request, 4}}
             ]
    end

    test "tuple", %{empty_call_graph: call_graph} do
      tuple = {%IR.AtomType{value: Module1}, %IR.AtomType{value: Module5}}
      result = build(call_graph, tuple, :vertex_1)

      assert result == call_graph

      assert sorted_vertices(call_graph) == [Module1, Module5, :vertex_1]

      assert sorted_edges(call_graph) == [
               {:vertex_1, Module1},
               {:vertex_1, Module5}
             ]
    end

    test "module with an OTP behaviour, with pausable execution on" do
      otp_vertex = otp_vertex(Module61)

      assert otp_edges(otp_call_graph_fixture(), Module61) == [
               {Module61, otp_vertex},
               {otp_vertex, {Module61, :child_spec, 1}},
               {otp_vertex, {Module61, :handle_call, 3}},
               {otp_vertex, {Module61, :handle_cast, 2}},
               {otp_vertex, {Module61, :handle_info, 2}},
               {otp_vertex, {Module61, :init, 1}},
               {otp_vertex, {Module61, :terminate, 2}}
             ]
    end

    test "module with an OTP behaviour, with pausable execution off", %{
      empty_call_graph: call_graph
    } do
      build(call_graph, IR.for_module(Module61))

      assert otp_edges(call_graph, Module61) == []
      refute has_vertex?(call_graph, otp_vertex(Module61))
    end

    test "module with child_spec/1 and no OTP behaviour, with pausable execution on", %{
      empty_call_graph: call_graph
    } do
      build(%{call_graph | pausable_execution?: true}, IR.for_module(Task))

      assert otp_edges(call_graph, Task) == [{otp_vertex(Task), {Task, :child_spec, 1}}]
    end

    test "module with neither child_spec/1 nor an OTP behaviour, with pausable execution on", %{
      empty_call_graph: call_graph
    } do
      build(%{call_graph | pausable_execution?: true}, IR.for_module(Module9))

      refute has_vertex?(call_graph, otp_vertex(Module9))
    end

    test "function that gives a supervisor its children, only with pausable execution on", %{
      module_info_plt: module_info_plt
    } do
      child_edges = [
        {{Module62, :init, 1}, otp_vertex(Module61)},
        {{Module62, :init, 1}, otp_vertex(Module63)},
        {{Module62, :init, 1}, otp_vertex(Module66)},
        {{Module62, :init, 1}, {Module64, :start, 2}}
      ]

      pausable_call_graph = %{start(module_info_plt: module_info_plt) | pausable_execution?: true}
      build(pausable_call_graph, IR.for_module(Module62))

      assert child_edges -- edges(pausable_call_graph) == []

      plain_call_graph = %{start(module_info_plt: module_info_plt) | pausable_execution?: false}
      build(plain_call_graph, IR.for_module(Module62))

      assert child_edges -- edges(plain_call_graph) == child_edges
    end

    test "child specs that don't write out their start functions, only with pausable execution on" do
      pausable_call_graph = %{start() | pausable_execution?: true}
      build(pausable_call_graph, IR.for_module(Module67))

      unknown_module =
        {:indirect_call, {Module67, :my_fun_1, 2}, {nil, :start, 2}, [{:param, 1}, :other]}

      added_args = added_args_starts({Module67, :my_fun_1, 2}, :start, 3)
      unknown_args = {:indirect_call, {Module67, :my_fun_3, 1}, {Module64, :start, nil}, nil}

      assert indirect_calls(pausable_call_graph) ==
               [unknown_module | added_args] ++ [unknown_args]

      assert has_edge?(pausable_call_graph, {Module67, :my_fun_1, 2}, unknown_module)
      assert has_edge?(pausable_call_graph, {Module67, :my_fun_3, 1}, unknown_args)

      plain_call_graph = %{start() | pausable_execution?: false}
      build(plain_call_graph, IR.for_module(Module67))

      assert indirect_calls(plain_call_graph) == []
    end

    test "protocol's function gets no indirect calls of its child specs, with pausable execution on",
         %{empty_call_graph: call_graph} do
      build(%{call_graph | pausable_execution?: true}, protocol_1_with_child_spec_ir())

      assert has_vertex?(call_graph, {Protocol1, :my_fun, 1})
      assert indirect_calls(call_graph) == []
    end

    test "function that starts a server written in Erlang, only with pausable execution on" do
      ir = %IR.RemoteFunctionCall{
        module: %IR.AtomType{value: GenServer},
        function: :start_link,
        args: [%IR.AtomType{value: :my_server}, %IR.AtomType{value: :named_server}]
      }

      clause = %IR.FunctionClause{
        params: [],
        guards: [],
        body: %IR.Block{expressions: [ir]}
      }

      function_def = %IR.FunctionDefinition{name: :my_fun, arity: 0, clause: clause}

      pausable_call_graph = %{start() | pausable_execution?: true}
      build(pausable_call_graph, function_def, Module1)

      assert otp_edges(pausable_call_graph, :my_server) == [
               {{Module1, :my_fun, 0}, otp_vertex(:my_server)}
             ]

      plain_call_graph = %{start() | pausable_execution?: false}
      build(plain_call_graph, function_def, Module1)

      refute has_vertex?(plain_call_graph, otp_vertex(:my_server))
    end

    test "function that makes a running server switch to an Erlang module, only with pausable execution on" do
      ir = %IR.TupleType{
        data: [%IR.AtomType{value: :change_callback_module}, %IR.AtomType{value: :my_server}]
      }

      clause = %IR.FunctionClause{
        params: [],
        guards: [],
        body: %IR.Block{expressions: [ir]}
      }

      function_def = %IR.FunctionDefinition{name: :my_fun, arity: 0, clause: clause}

      pausable_call_graph = %{start() | pausable_execution?: true}
      build(pausable_call_graph, function_def, Module1)

      assert otp_edges(pausable_call_graph, :my_server) == [
               {{Module1, :my_fun, 0}, otp_vertex(:my_server)}
             ]

      plain_call_graph = %{start() | pausable_execution?: false}
      build(plain_call_graph, function_def, Module1)

      refute has_vertex?(plain_call_graph, otp_vertex(:my_server))
    end

    test "protocol metadata function gets no children, with pausable execution on", %{
      empty_call_graph: call_graph
    } do
      clause = %IR.FunctionClause{
        params: [],
        guards: [],
        body: %IR.Block{
          expressions: [%IR.ListType{data: [%IR.AtomType{value: Module63}]}]
        }
      }

      pausable_call_graph = %{call_graph | pausable_execution?: true}

      for name <- [:__protocol__, :my_fun] do
        function_def = %IR.FunctionDefinition{name: name, arity: 1, clause: clause}
        build(pausable_call_graph, function_def, Protocol1)
      end

      assert otp_edges(call_graph, Module63) == [
               {{Protocol1, :my_fun, 1}, otp_vertex(Module63)}
             ]
    end
  end

  test "build_for_module/3", %{empty_call_graph: call_graph} do
    ir = %IR.ModuleDefinition{
      module: %IR.AtomType{value: Module11},
      body: %IR.Block{
        expressions: [
          %IR.AtomType{value: Module5},
          %IR.AtomType{value: Module6}
        ]
      }
    }

    ir_plt = PLT.start(items: [{Module11, ir}])

    assert build_for_module(call_graph, ir_plt, Module11) == call_graph

    assert sorted_vertices(call_graph) == [
             Module11,
             Module5,
             Module6,
             {Module11, :__params__, 0},
             {Module11, :__route__, 0}
           ]

    assert sorted_edges(call_graph) == [
             {Module11, Module5},
             {Module11, Module6},
             {Module11, {Module11, :__params__, 0}},
             {Module11, {Module11, :__route__, 0}}
           ]
  end

  test "built_in_protocol_types/0" do
    result = built_in_protocol_types()

    assert Any in result
    assert Integer in result
    assert Map in result

    refute MapSet in result
  end

  describe "build_chunk_reach/4" do
    test "asks for nothing when the graph holds every module" do
      modules = reach_modules()
      call_graph = reach_full(modules)

      result =
        build_chunk_reach(
          call_graph,
          [ReachTest.Page],
          [ReachTest.Layout, ReachTest.Named],
          &reach_build(call_graph, modules, &1)
        )

      assert result.built_modules == []
    end

    test "builds the implementation for a type no code names and what only it calls" do
      modules = reach_modules()
      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])

      refute ReachTest.Proto.TypeB in modules(call_graph)

      result =
        build_chunk_reach(
          call_graph,
          [ReachTest.Page],
          [ReachTest.Layout, ReachTest.Named],
          &reach_build(call_graph, modules, &1)
        )

      assert result.built_modules == [ReachTest.Proto.TypeB, ReachTest.TypeB, ReachTest.Unreached]

      assert ReachTest.Proto.TypeB in modules(call_graph)
      assert ReachTest.Unreached in modules(call_graph)

      assert has_edge?(
               call_graph,
               {ReachTest.Proto.TypeB, :fun, 1},
               {ReachTest.Unreached, :fun, 0}
             )
    end

    test "walks the server code of a component a chunk reaches apart from its client code" do
      modules =
        Map.merge(reach_modules_with_chunk_only_protocol(), %{
          ReachTest.Component =>
            {%{component?: true},
             [
               {:init, 3, [{ReachTest.Late, :fun, 0}, {ReachTest.Proto2, :fun, 1}]},
               {:template, 0, [{ReachTest.NamedHelper, :fun, 0}]}
             ]},
          ReachTest.Proto.TypeB => reach_impl(ReachTest.TypeB, [ReachTest.Component])
        })

      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])

      result =
        build_chunk_reach(
          call_graph,
          [ReachTest.Page],
          [ReachTest.Layout, ReachTest.Named],
          &reach_build(call_graph, modules, &1)
        )

      assert ReachTest.Component in result.built_modules
      assert ReachTest.Late in result.built_modules
      refute ReachTest.Proto2 in result.built_modules
      refute ReachTest.Proto2.TypeC in result.built_modules
    end

    test "builds the module of a gated function that only a chunk's code can need" do
      modules =
        [@light_format]
        |> reach_modules_with_format()
        |> Map.put(
          ReachTest.Proto.TypeB,
          reach_impl(ReachTest.TypeB, [@heavy_format])
        )

      {call_graph, built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])
      refute :io_lib_pretty in built_modules

      result =
        build_chunk_reach(
          call_graph,
          [ReachTest.Page],
          [ReachTest.Layout, ReachTest.Named],
          &reach_build(call_graph, modules, &1)
        )

      assert :io_lib_pretty in result.built_modules
    end

    # The page calls no function of :io_lib itself, so its walk leaves no gated call. The rule its
    # call by name turns off for the chunks opens the one of the chunk's own code.
    test "builds the module of a gated function when only a page calls a guarded one by its name" do
      modules =
        [@format_by_name]
        |> reach_modules_with_format()
        |> Map.put(
          ReachTest.Proto.TypeB,
          reach_impl(ReachTest.TypeB, [@light_format])
        )

      {call_graph, built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])
      refute :io_lib_pretty in built_modules
      add_edge(call_graph, option_by_name_vertex(:pretty_print), option_vertex(:pretty_print))

      result =
        build_chunk_reach(
          call_graph,
          [ReachTest.Page],
          [ReachTest.Layout, ReachTest.Named],
          &reach_build(call_graph, modules, &1)
        )

      assert :io_lib_pretty in result.built_modules
    end

    test "builds the module of a page's gated function when only a chunk calls a guarded one by its name" do
      modules =
        [@light_format]
        |> reach_modules_with_format()
        |> Map.put(ReachTest.Proto.TypeB, reach_impl(ReachTest.TypeB, [@format_by_name]))

      {call_graph, built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])
      refute :io_lib_pretty in built_modules
      add_edge(call_graph, option_by_name_vertex(:pretty_print), option_vertex(:pretty_print))

      result =
        build_chunk_reach(
          call_graph,
          [ReachTest.Page],
          [ReachTest.Layout, ReachTest.Named],
          &reach_build(call_graph, modules, &1)
        )

      assert :io_lib_pretty in result.built_modules
    end

    test "builds an exception type no code names and what only its message function calls" do
      modules = reach_modules_with_exception()
      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])

      refute ReachTest.Error in modules(call_graph)

      result =
        build_chunk_reach(
          call_graph,
          [ReachTest.Page],
          [ReachTest.Layout, ReachTest.Named],
          &reach_build(call_graph, modules, &1)
        )

      assert result.built_modules == [
               ReachTest.Proto.TypeB,
               ReachTest.TypeB,
               ReachTest.Error,
               ReachTest.MessageHelper,
               ReachTest.Unreached
             ]

      assert has_edge?(
               call_graph,
               {ReachTest.Error, :message, 1},
               {ReachTest.MessageHelper, :fun, 0}
             )
    end

    test "builds a struct type no code names" do
      modules = reach_modules()
      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])

      refute ReachTest.TypeB in modules(call_graph)

      build_chunk_reach(
        call_graph,
        [ReachTest.Page],
        [ReachTest.Layout, ReachTest.Named],
        &reach_build(call_graph, modules, &1)
      )

      assert ReachTest.TypeB in modules(call_graph)
      assert has_vertex?(call_graph, {ReachTest.TypeB, :__struct__, 0})
      assert has_vertex?(call_graph, {ReachTest.TypeB, :__struct__, 1})
    end

    # The walk reaches the server-only function, so the module that defines it is built. The type is
    # one no code names, so the walk of build_reach/3 doesn't enter its implementation.
    test "builds nothing only a server-only function calls" do
      modules = reach_modules_with_sql_impl(ReachTest.Proto.TypeB, ReachTest.TypeB)
      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])

      result =
        build_chunk_reach(
          call_graph,
          [ReachTest.Page],
          [ReachTest.Layout, ReachTest.Named],
          &reach_build(call_graph, modules, &1)
        )

      refute DBConnection in result.built_modules
      refute Postgrex in result.built_modules

      assert Hologram.DB in result.built_modules
    end

    # No code names TypeC, and the protocol Proto2 is called by an implementation alone, so no page
    # can dispatch it: its implementations are built as part of what the calling implementation
    # reaches, and give the type no entry of their own. The type's struct functions are its entries.
    test "builds every implementation of a protocol only an implementation calls, with no entry of its own" do
      modules = reach_modules_with_chunk_only_protocol()

      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])

      result =
        build_chunk_reach(
          call_graph,
          [ReachTest.Page],
          [ReachTest.Layout, ReachTest.Named],
          &reach_build(call_graph, modules, &1)
        )

      assert result.built_modules == [
               ReachTest.Proto.TypeB,
               ReachTest.TypeB,
               ReachTest.TypeC,
               ReachTest.Proto2,
               ReachTest.Proto2.TypeC
             ]

      assert has_vertex?(call_graph, {ReachTest.Proto2.TypeC, :fun, 1})

      assert result.entries_by_type[ReachTest.TypeC] == [
               {ReachTest.TypeC, :__struct__, 0},
               {ReachTest.TypeC, :__struct__, 1}
             ]
    end

    test "doesn't build what only the Elixir body of a manually ported function an implementation calls does" do
      modules =
        []
        |> reach_modules_with_ported_function()
        |> Map.put(
          ReachTest.Proto.TypeB,
          reach_impl(ReachTest.TypeB, [
            {Code, :ensure_compiled, 1},
            {ReachTest.Unreached, :fun, 0}
          ])
        )

      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])

      result =
        build_chunk_reach(
          call_graph,
          [ReachTest.Page],
          [ReachTest.Layout, ReachTest.Named],
          &reach_build(call_graph, modules, &1)
        )

      assert ReachTest.Unreached in result.built_modules
      refute ReachTest.PortHelper in modules(call_graph)
    end

    test "doesn't build what only a server-only function an implementation calls does" do
      modules =
        Map.put(
          reach_modules_with_server_only_function(),
          ReachTest.Proto.TypeB,
          reach_impl(ReachTest.TypeB, [{Hologram.DB, :sql, 3}])
        )

      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])

      result =
        build_chunk_reach(
          call_graph,
          [ReachTest.Page],
          [ReachTest.Layout, ReachTest.Named],
          &reach_build(call_graph, modules, &1)
        )

      assert Hologram.DB in result.built_modules
      refute ReachTest.SqlHelper in modules(call_graph)
    end

    # Kernel.inspect/1 runs as hand-written JavaScript on the client, so the protocol its Elixir
    # body calls is not one the client can dispatch.
    test "leaves out a protocol only the Elixir body of a manually ported function calls" do
      modules = reach_modules_with_inspected_protocol([{Kernel, :inspect, 1}])
      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])

      result =
        build_chunk_reach(
          call_graph,
          [ReachTest.Page],
          [ReachTest.Layout, ReachTest.Named],
          &reach_build(call_graph, modules, &1)
        )

      assert {Kernel, :inspect, 1} in manually_ported_elixir_mfas()
      assert has_edge?(call_graph, {Kernel, :inspect, 1}, {ReachTest.Proto3, :fun, 1})

      assert result.client_protocols == MapSet.new([ReachTest.Proto])

      assert result.entries_by_type[ReachTest.TypeA] == [
               {ReachTest.Proto.TypeA, :__impl__, 1},
               {ReachTest.Proto.TypeA, :fun, 1},
               {ReachTest.TypeA, :__struct__, 0},
               {ReachTest.TypeA, :__struct__, 1}
             ]
    end

    test "counts a protocol the page calls itself among the client protocols" do
      modules = reach_modules_with_inspected_protocol([{ReachTest.Proto3, :fun, 1}])
      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])

      result =
        build_chunk_reach(
          call_graph,
          [ReachTest.Page],
          [ReachTest.Layout, ReachTest.Named],
          &reach_build(call_graph, modules, &1)
        )

      assert result.client_protocols == MapSet.new([ReachTest.Proto, ReachTest.Proto3])

      assert result.entries_by_type[ReachTest.TypeA] == [
               {ReachTest.Proto.TypeA, :__impl__, 1},
               {ReachTest.Proto.TypeA, :fun, 1},
               {ReachTest.Proto3.TypeA, :__impl__, 1},
               {ReachTest.Proto3.TypeA, :fun, 1},
               {ReachTest.TypeA, :__struct__, 0},
               {ReachTest.TypeA, :__struct__, 1}
             ]
    end

    test "counts a protocol the template of a component only server code names calls among the client protocols" do
      modules =
        Map.put(
          reach_modules_with_chunk_only_protocol(),
          ReachTest.Named,
          {%{component?: true}, [{:template, 0, [{ReachTest.Proto2, :fun, 1}]}]}
        )

      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])

      result =
        build_chunk_reach(
          call_graph,
          [ReachTest.Page],
          [ReachTest.Layout, ReachTest.Named],
          &reach_build(call_graph, modules, &1)
        )

      assert result.client_protocols == MapSet.new([ReachTest.Proto, ReachTest.Proto2])
    end

    # The first walk builds the component, whose template calls a protocol, so the second one finds
    # that call in the graph.
    test "returns the same client protocols and entries once a component only a chunk reaches is built" do
      modules =
        Map.merge(reach_modules_with_chunk_only_protocol(), %{
          ReachTest.Component =>
            {%{component?: true}, [{:template, 0, [{ReachTest.Proto2, :fun, 1}]}]},
          ReachTest.Proto.TypeB => reach_impl(ReachTest.TypeB, [ReachTest.Component])
        })

      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])

      [first_result, second_result] =
        for _walk <- 1..2 do
          build_chunk_reach(
            call_graph,
            [ReachTest.Page],
            [ReachTest.Component, ReachTest.Layout, ReachTest.Named],
            &reach_build(call_graph, modules, &1)
          )
        end

      assert ReachTest.Component in first_result.built_modules
      assert ReachTest.Proto2.TypeC in first_result.built_modules
      assert first_result.client_protocols == MapSet.new([ReachTest.Proto])

      assert second_result == %{first_result | built_modules: []}
    end

    test "leaves the reach of build_reach/3 as it is" do
      modules = reach_modules()
      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])
      reach = reach_state(call_graph)

      build_chunk_reach(
        call_graph,
        [ReachTest.Page],
        [ReachTest.Layout, ReachTest.Named],
        &reach_build(call_graph, modules, &1)
      )

      assert reach_state(call_graph) == reach
    end

    test "returns the client protocols" do
      modules = reach_modules_with_chunk_only_protocol()
      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])

      result =
        build_chunk_reach(
          call_graph,
          [ReachTest.Page],
          [ReachTest.Layout, ReachTest.Named],
          &reach_build(call_graph, modules, &1)
        )

      assert result.client_protocols == MapSet.new([ReachTest.Proto])
    end

    test "returns the entry vertices of every struct type by type" do
      modules = reach_modules()
      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])

      result =
        build_chunk_reach(
          call_graph,
          [ReachTest.Page],
          [ReachTest.Layout, ReachTest.Named],
          &reach_build(call_graph, modules, &1)
        )

      assert result.entries_by_type == %{
               ReachTest.TypeA => [
                 {ReachTest.Proto.TypeA, :__impl__, 1},
                 {ReachTest.Proto.TypeA, :fun, 1},
                 {ReachTest.TypeA, :__struct__, 0},
                 {ReachTest.TypeA, :__struct__, 1}
               ],
               ReachTest.TypeB => [
                 {ReachTest.Proto.TypeB, :__impl__, 1},
                 {ReachTest.Proto.TypeB, :fun, 1},
                 {ReachTest.TypeB, :__struct__, 0},
                 {ReachTest.TypeB, :__struct__, 1}
               ]
             }
    end
  end

  describe "build_beam_module/4" do
    test "puts gated calls between the functions" do
      from = {:erl_features, :keywords, 1}
      to = {:erl_features, :format_error, 2}
      gated_call = gated_call_vertex(:unknown_feature, from, to)

      info = erlang_info(%{{:keywords, 1} => [to], {:other, 0} => [to], {:format_error, 2} => []})
      call_graph = build_beam_module(start(), :erl_features, info, nil)

      assert sorted_edges(call_graph) ==
               Enum.sort([
                 {from, gated_call},
                 {gated_call, to},
                 {{:erl_features, :other, 0}, to}
               ])
    end

    test "adds the edges of each kind of call", %{empty_call_graph: call_graph} do
      info =
        erlang_info(%{
          {:run, 1} => [
            :callback,
            {:local, {:helper, 2}},
            {:lists, :reverse, 1},
            {Enum, :reverse, 1},
            {:records, :other_module}
          ],
          {:helper, 2} => []
        })

      assert build_beam_module(call_graph, :my_module, info, nil) == call_graph

      expected =
        Enum.sort([
          {{:my_module, :run, 1}, callback_call_vertex()},
          {{:my_module, :run, 1}, {:my_module, :helper, 2}},
          {{:my_module, :run, 1}, {:lists, :reverse, 1}},
          {{:my_module, :run, 1}, {Enum, :reverse, 1}},
          {{:my_module, :run, 1}, records_vertex(:other_module)}
        ])

      result =
        call_graph
        |> edges()
        |> Enum.sort()

      assert result == expected
    end

    test "adds the edges to the option vertices", %{empty_call_graph: call_graph} do
      info =
        erlang_info(%{
          {:fun_1, 0} => [{:option, :pretty_print}],
          {:fun_2, 0} => [{:option_by_name, :unknown_feature}]
        })

      build_beam_module(call_graph, :my_module, info, nil)

      assert sorted_edges(call_graph) == [
               {{:my_module, :fun_1, 0}, option_vertex(:pretty_print)},
               {{:my_module, :fun_2, 0}, option_by_name_vertex(:unknown_feature)}
             ]
    end

    # write1/4 writes every kind of term, also for a format that needs no pretty printer.
    test "adds no edge to an option vertex from the functions of io_lib every format reaches",
         %{empty_call_graph: call_graph} do
      build_beam_module(call_graph, :io_lib, CompiledErlang.info(:io_lib, @erlang_js_dir), nil)

      from_vertices = for {from_vertex, _to_vertex} <- option_edges(call_graph), do: from_vertex

      assert has_vertex?(call_graph, {:io_lib, :write1, 4})
      refute {:io_lib, :write1, 4} in from_vertices
      refute {:io_lib, :format, 2} in from_vertices
      assert {:io_lib, :do_format_prompt, 2} in from_vertices
    end

    test "adds the same edges to the option vertices as the IR build", %{
      empty_call_graph: ir_call_graph
    } do
      beam_call_graph =
        start(erlang_info_plt: PLT.start(), beam_elixir_modules: MapSet.new([Module59]))

      info = CompiledErlang.info(Module59, @erlang_js_dir)
      build_beam_module(beam_call_graph, Module59, info, nil)
      build(ir_call_graph, IR.for_module(Module59))

      expected = [
        {{Module59, :by_name, 2}, option_by_name_vertex(:pretty_print)},
        {{Module59, :heavy_format, 1}, option_vertex(:pretty_print)}
      ]

      assert option_edges(ir_call_graph) == expected
      assert option_edges(beam_call_graph) == expected
    end

    test "adds the edge of a function that starts a server to the OTP vertex of its module",
         %{empty_call_graph: call_graph} do
      info = erlang_info(%{{:run, 0} => [{:otp, :my_server}, {:otp, MyServer}]})

      build_beam_module(call_graph, :my_module, info, nil)

      assert sorted_edges(call_graph) == [
               {{:my_module, :run, 0}, otp_vertex(MyServer)},
               {{:my_module, :run, 0}, otp_vertex(:my_server)}
             ]
    end

    test "adds the edges of an Erlang module's OTP vertex, only with pausable execution on" do
      info =
        erlang_info(%{{:handle_call, 3} => [], {:init, 1} => []},
          otp_callbacks: [handle_call: 3, init: 1]
        )

      pausable_call_graph = %{start() | pausable_execution?: true}
      build_beam_module(pausable_call_graph, :my_server, info, nil)

      assert sorted_edges(pausable_call_graph) == [
               {otp_vertex(:my_server), {:my_server, :handle_call, 3}},
               {otp_vertex(:my_server), {:my_server, :init, 1}}
             ]

      plain_call_graph = %{start() | pausable_execution?: false}
      build_beam_module(plain_call_graph, :my_server, info, nil)

      assert edges(plain_call_graph) == []
    end

    test "adds an edge to the module's records for each compiled function when it defines some",
         %{empty_call_graph: call_graph} do
      info =
        erlang_info(
          %{{:fun_1, 0} => [{:records, :my_module}], {:fun_2, 0} => []},
          records?: true,
          skipped: [fun_3: 0]
        )

      build_beam_module(call_graph, :my_module, info, nil)

      result =
        call_graph
        |> edges()
        |> Enum.sort()

      assert result == [
               {{:my_module, :fun_1, 0}, records_vertex(:my_module)},
               {{:my_module, :fun_2, 0}, records_vertex(:my_module)}
             ]
    end

    test "adds no edge to the records of an Elixir-named module", %{empty_call_graph: call_graph} do
      info = erlang_info(%{{:run, 0} => [{:records, MyModule}]})

      build_beam_module(call_graph, :my_module, info, nil)

      assert edges(call_graph) == []
    end

    test "adds an edge to the error_info formatter of a function raising with erlang:error/3",
         %{empty_call_graph: call_graph} do
      build_beam_module(call_graph, :base64, CompiledErlang.info(:base64, @erlang_js_dir), nil)

      assert has_edge?(call_graph, {:base64, :decode_binary, 6}, {:base64, :format_error, 2})
    end

    test "adds the same edge as the IR to the formatter an error_info map built at runtime names",
         %{empty_call_graph: ir_call_graph} do
      beam_call_graph =
        start(erlang_info_plt: PLT.start(), beam_elixir_modules: MapSet.new([BytecodeModule1]))

      info = CompiledErlang.info(BytecodeModule1, @erlang_js_dir)
      build_beam_module(beam_call_graph, BytecodeModule1, info, nil)
      build(ir_call_graph, IR.for_module(BytecodeModule1))

      from_vertex = {BytecodeModule1, :runtime_map_formatter, 1}
      to_vertex = {:my_formatter_module, :fmt, 2}

      assert has_edge?(ir_call_graph, from_vertex, to_vertex)
      assert has_edge?(beam_call_graph, from_vertex, to_vertex)
    end

    test "adds an edge to the function a spelled-out spawn/3 names",
         %{empty_call_graph: call_graph} do
      build_beam_module(call_graph, :heart, CompiledErlang.info(:heart, @erlang_js_dir), nil)

      assert has_edge?(call_graph, {:heart, :start, 0}, {:heart, :init, 2})
    end

    test "adds an edge to the function a spelled-out hibernate/3 names",
         %{empty_call_graph: call_graph} do
      build_beam_module(
        call_graph,
        :proc_lib,
        CompiledErlang.info(:proc_lib, @erlang_js_dir),
        nil
      )

      assert has_edge?(call_graph, {:proc_lib, :hibernate, 3}, {:proc_lib, :wake_up, 3})
    end

    test "adds an edge to each module a function names by its alias atom",
         %{empty_call_graph: call_graph} do
      info = erlang_info(%{{:run, 0} => [{:module, Module1}, {:module, Module2}]})

      build_beam_module(call_graph, MyModule, info, nil)

      result =
        call_graph
        |> edges()
        |> Enum.sort()

      assert result == [{{MyModule, :run, 0}, Module1}, {{MyModule, :run, 0}, Module2}]
    end

    test "adds no edge to the modules the reflection functions name",
         %{empty_call_graph: call_graph} do
      calls = [{:module, Module1}]

      info =
        erlang_info(%{
          {:__info__, 1} => calls,
          {:module_info, 0} => calls,
          {:module_info, 1} => calls,
          {:behaviour_info, 1} => calls
        })

      build_beam_module(call_graph, MyModule, info, nil)

      assert edges(call_graph) == []
    end

    test "adds no edge to the modules a consolidated protocol's metadata functions name",
         %{empty_call_graph: call_graph} do
      info = CompiledErlang.info(String.Chars, @erlang_js_dir)
      metadata_functions = [__protocol__: 1, impl_for: 1]

      for function <- metadata_functions do
        assert Enum.any?(info.compiled[function], &match?({:module, _module}, &1))
      end

      build_beam_module(call_graph, String.Chars, info, nil)

      from_vertices =
        for {function, arity} <- metadata_functions, do: {String.Chars, function, arity}

      module_edges =
        call_graph
        |> edges()
        |> Enum.filter(fn {from_vertex, to_vertex} ->
          from_vertex in from_vertices and is_atom(to_vertex)
        end)

      assert module_edges == []
    end

    test "adds the edges to the functions a consolidated protocol's metadata functions call",
         %{empty_call_graph: call_graph} do
      info = CompiledErlang.info(String.Chars, @erlang_js_dir)

      build_beam_module(call_graph, String.Chars, info, nil)

      from_vertex = {String.Chars, :impl_for!, 1}

      assert has_edge?(call_graph, from_vertex, {String.Chars, :impl_for, 1})
      assert has_edge?(call_graph, from_vertex, {Protocol.UndefinedError, :exception, 1})
      assert has_edge?(call_graph, from_vertex, {:erlang, :error, 1})
    end

    test "adds the edge to the function Protocol.UndefinedError's message calls",
         %{module_info_plt: module_info_plt} do
      call_graph = start(erlang_info_plt: PLT.start(), module_info_plt: module_info_plt)
      info = CompiledErlang.info(String.Chars, @erlang_js_dir)
      from_vertex = {String.Chars, :impl_for!, 1}
      to_vertex = {String.Chars, :__protocol__, 1}

      build_beam_module(call_graph, String.Chars, info, nil)
      assert has_edge?(call_graph, from_vertex, to_vertex)

      patch_erlang_modules(call_graph, PLT.start(), %{String.Chars => info})
      assert has_edge?(call_graph, from_vertex, to_vertex)
    end

    test "builds an Elixir module with a vertex per function and the edges of its module vertex",
         %{empty_call_graph: call_graph} do
      info = CompiledErlang.info(Module45, @erlang_js_dir)

      build_beam_module(call_graph, Module45, info, nil)

      assert Module45 in modules(call_graph)

      for {function, arity} <- Map.keys(info.compiled) do
        assert has_vertex?(call_graph, {Module45, function, arity})
      end

      assert has_vertex?(call_graph, {Module45, :my_fun_3, 0})

      assert has_edge?(call_graph, {Module45, :my_fun_1, 1}, {Enum, :map, 2})
      assert has_edge?(call_graph, {Module45, :my_fun_1, 1}, {Module45, :"-my_fun_1/1-fun-0-", 1})
      assert has_edge?(call_graph, {Module45, :"-my_fun_1/1-fun-0-", 1}, {Module45, :my_fun_2, 1})
      assert has_edge?(call_graph, {Module45, :my_fun_2, 1}, {Module46, :my_fun, 1})
      assert has_edge?(call_graph, {Module45, :my_fun_4, 0}, Struct1)

      assert has_edge?(call_graph, Module45, {Module45, :__struct__, 0})
      assert has_edge?(call_graph, Module45, {Module45, :__struct__, 1})
    end

    test "adds no edge to the callback call vertex from a protocol's functions",
         %{empty_call_graph: call_graph} do
      info = CompiledErlang.info(Protocol1, @erlang_js_dir)
      assert :callback in info.compiled[{:my_fun, 1}]

      build_beam_module(call_graph, Protocol1, info, nil)

      assert has_edge?(call_graph, {Protocol1, :my_fun, 1}, {Protocol1, :impl_for!, 1})
      refute has_edge?(call_graph, {Protocol1, :my_fun, 1}, callback_call_vertex())
    end

    test "adds the edges of an Elixir module to the callback call vertex",
         %{empty_call_graph: call_graph} do
      info = erlang_info(%{{:run, 0} => [:callback]})

      build_beam_module(call_graph, MyModule, info, nil)

      assert has_edge?(call_graph, {MyModule, :run, 0}, callback_call_vertex())
    end

    test "adds no module and no module vertex edges when the BEAM file is gone",
         %{empty_call_graph: call_graph} do
      info = %{erlang_info(%{}) | beam_path: nil, digest: :missing}

      build_beam_module(call_graph, Struct1, info, nil)

      assert modules(call_graph) == MapSet.new()
      assert edges(call_graph) == []
    end

    test "adds the edges of an Erlang module only from its calls",
         %{empty_call_graph: call_graph} do
      info = erlang_info(%{{:run, 0} => []})

      build_beam_module(call_graph, :my_module, info, nil)

      assert modules(call_graph) == MapSet.new()
      assert vertices(call_graph) == []
    end

    test "puts a dynamic call on the compiled function of the same name",
         %{empty_call_graph: call_graph} do
      info = CompiledErlang.info(Module47, @erlang_js_dir)

      build_beam_module(call_graph, Module47, info, IR.for_module(Module47))

      dynamic_call = {:dynamic_call, {Module47, :my_fun_1, 1}, :__changeset__, 0, {:param, 0}}

      assert has_edge?(call_graph, {Module47, :my_fun_1, 1}, dynamic_call)
    end

    test "puts a dynamic call of a function erlc inlined away on its callers",
         %{empty_call_graph: call_graph} do
      info = CompiledErlang.info(Module47, @erlang_js_dir)
      refute Map.has_key?(info.compiled, {:my_fun_3, 1})

      build_beam_module(call_graph, Module47, info, IR.for_module(Module47))

      dynamic_call = {:dynamic_call, {Module47, :my_fun_3, 1}, :__schema__, 1, {:param, 0}}

      assert has_edge?(call_graph, {Module47, :my_fun_2, 1}, dynamic_call)
      refute has_vertex?(call_graph, {Module47, :my_fun_3, 1})
    end

    test "puts a dynamic call of a function erlc inlined but kept on the callers it inlined it into",
         %{empty_call_graph: call_graph} do
      info =
        erlang_info(%{
          {:my_fun_1, 1} => [],
          {:my_fun_2, 1} => [],
          {:my_fun_3, 1} => []
        })

      build_beam_module(call_graph, Module47, info, IR.for_module(Module47))

      dynamic_call = {:dynamic_call, {Module47, :my_fun_3, 1}, :__schema__, 1, {:param, 0}}

      assert has_edge?(call_graph, {Module47, :my_fun_3, 1}, dynamic_call)
      assert has_edge?(call_graph, {Module47, :my_fun_2, 1}, dynamic_call)
    end

    test "puts a dynamic call only on its function when every caller calls it",
         %{empty_call_graph: call_graph} do
      info =
        erlang_info(%{{:my_fun_1, 1} => [], {:my_fun_2, 1} => [{:local, {:my_fun_3, 1}}]},
          skipped: [my_fun_3: 1]
        )

      build_beam_module(call_graph, Module47, info, IR.for_module(Module47))

      dynamic_call = {:dynamic_call, {Module47, :my_fun_3, 1}, :__schema__, 1, {:param, 0}}

      assert has_edge?(call_graph, {Module47, :my_fun_3, 1}, dynamic_call)
      refute has_edge?(call_graph, {Module47, :my_fun_2, 1}, dynamic_call)
    end

    test "puts a dynamic call on the callers of an inlined-away caller",
         %{empty_call_graph: call_graph} do
      module_def = %IR.ModuleDefinition{
        module: %IR.AtomType{value: MyModule},
        body: %IR.Block{
          expressions: [
            fun_def_ir(:outer, %IR.LocalFunctionCall{
              function: :middle,
              args: [%IR.Variable{name: :x, version: 0}]
            }),
            fun_def_ir(:middle, %IR.LocalFunctionCall{
              function: :inner,
              args: [%IR.Variable{name: :x, version: 0}]
            }),
            fun_def_ir(:inner, %IR.RemoteFunctionCall{
              module: %IR.Variable{name: :x, version: 0},
              function: :__changeset__,
              args: []
            })
          ]
        }
      }

      info = erlang_info(%{{:outer, 1} => []})

      build_beam_module(call_graph, MyModule, info, module_def)

      dynamic_call = {:dynamic_call, {MyModule, :inner, 1}, :__changeset__, 0, {:param, 0}}

      assert has_edge?(call_graph, {MyModule, :outer, 1}, dynamic_call)
    end

    test "adds the edges of the functions the clause heads call",
         %{empty_call_graph: call_graph} do
      info = CompiledErlang.info(Module50, @erlang_js_dir)

      build_beam_module(call_graph, Module50, info, IR.for_module(Module50))

      my_fun_1 = {Module50, :my_fun_1, 1}
      my_fun_2 = {Module50, :my_fun_2, 1}

      assert has_edge?(call_graph, my_fun_1, {:erlang, :is_number, 1})
      assert has_edge?(call_graph, my_fun_1, {:erlang, :is_binary, 1})
      assert has_edge?(call_graph, my_fun_2, {:erlang, :>, 2})

      # The encoder writes it as a JavaScript operator.
      refute has_edge?(call_graph, my_fun_1, {:erlang, :orelse, 2})
    end

    test "adds no edges of the clause heads of a function erlc inlined away",
         %{empty_call_graph: call_graph} do
      info = CompiledErlang.info(Module50, @erlang_js_dir)
      refute Map.has_key?(info.compiled, {:my_fun_4, 1})

      build_beam_module(call_graph, Module50, info, IR.for_module(Module50))

      refute has_vertex?(call_graph, {Module50, :my_fun_4, 1})
      refute has_vertex?(call_graph, {:erlang, :is_pid, 1})
    end

    test "puts an indirect call on the compiled function of the same name",
         %{empty_call_graph: call_graph} do
      info = CompiledErlang.info(Module49, @erlang_js_dir)

      build_beam_module(call_graph, Module49, info, IR.for_module(Module49))

      indirect_call =
        {:indirect_call, {Module49, :my_fun_1, 2}, {nil, :build, 1}, [{:param, 1}]}

      assert has_edge?(call_graph, {Module49, :my_fun_1, 2}, indirect_call)
    end

    test "puts an indirect call of a function erlc inlined away on its callers",
         %{empty_call_graph: call_graph} do
      info = CompiledErlang.info(Module49, @erlang_js_dir)
      refute Map.has_key?(info.compiled, {:my_fun_3, 2})

      build_beam_module(call_graph, Module49, info, IR.for_module(Module49))

      indirect_call =
        {:indirect_call, {Module49, :my_fun_3, 2}, {nil, :build_inlined, 1}, [{:param, 1}]}

      assert has_edge?(call_graph, {Module49, :my_fun_2, 2}, indirect_call)
      refute has_vertex?(call_graph, {Module49, :my_fun_3, 2})
    end

    test "puts the children a function erlc inlined away gives a supervisor on its callers, only with pausable execution on",
         %{module_info_plt: module_info_plt} do
      info = CompiledErlang.info(Module65, @erlang_js_dir)
      refute Map.has_key?(info.compiled, {:my_fun_2, 1})

      child_edges = [
        {{Module65, :my_fun_1, 1}, otp_vertex(Module63)},
        {{Module65, :my_fun_1, 1}, {Module64, :start, 2}}
      ]

      pausable_call_graph = %{start(module_info_plt: module_info_plt) | pausable_execution?: true}
      build_beam_module(pausable_call_graph, Module65, info, IR.for_module(Module65))

      assert child_edges -- edges(pausable_call_graph) == []
      refute has_vertex?(pausable_call_graph, {Module65, :my_fun_2, 1})

      plain_call_graph = %{start(module_info_plt: module_info_plt) | pausable_execution?: false}
      build_beam_module(plain_call_graph, Module65, info, IR.for_module(Module65))

      assert child_edges -- edges(plain_call_graph) == child_edges
    end

    test "adds the indirect calls of child specs, on the callers of a function erlc inlined away too, only with pausable execution on" do
      info = CompiledErlang.info(Module67, @erlang_js_dir)
      refute Map.has_key?(info.compiled, {:my_fun_3, 1})

      unknown_module =
        {:indirect_call, {Module67, :my_fun_1, 2}, {nil, :start, 2}, [{:param, 1}, :other]}

      added_args = added_args_starts({Module67, :my_fun_1, 2}, :start, 3)
      unknown_args = {:indirect_call, {Module67, :my_fun_3, 1}, {Module64, :start, nil}, nil}

      pausable_call_graph = %{start() | pausable_execution?: true}
      build_beam_module(pausable_call_graph, Module67, info, IR.for_module(Module67))

      assert indirect_calls(pausable_call_graph) ==
               [unknown_module | added_args] ++ [unknown_args]

      assert has_edge?(pausable_call_graph, {Module67, :my_fun_1, 2}, unknown_module)
      assert has_edge?(pausable_call_graph, {Module67, :my_fun_2, 1}, unknown_args)

      plain_call_graph = %{start() | pausable_execution?: false}
      build_beam_module(plain_call_graph, Module67, info, IR.for_module(Module67))

      assert indirect_calls(plain_call_graph) == []
    end

    test "adds edges to the functions a spawn and a hibernate/3 name that the info misses",
         %{empty_call_graph: call_graph} do
      info = CompiledErlang.info(Module60, @erlang_js_dir)
      refute MapSet.member?(info.compiled[{:my_fun_1, 1}], {Module60, :target_1, 2})
      refute MapSet.member?(info.compiled[{:my_fun_2, 1}], {Module60, :target_2, 2})

      build_beam_module(call_graph, Module60, info, IR.for_module(Module60))

      assert has_edge?(call_graph, {Module60, :my_fun_1, 1}, {Module60, :target_1, 2})
      assert has_edge?(call_graph, {Module60, :my_fun_2, 1}, {Module60, :target_2, 2})
    end

    test "puts the edge to the function a spawn names on the callers of a function erlc inlined away",
         %{empty_call_graph: call_graph} do
      info = CompiledErlang.info(Module60, @erlang_js_dir)
      refute Map.has_key?(info.compiled, {:my_fun_4, 1})
      refute MapSet.member?(info.compiled[{:my_fun_3, 1}], {Module60, :target_3, 2})

      build_beam_module(call_graph, Module60, info, IR.for_module(Module60))

      assert has_edge?(call_graph, {Module60, :my_fun_3, 1}, {Module60, :target_3, 2})
      refute has_vertex?(call_graph, {Module60, :my_fun_4, 1})
    end

    test "adds no edge to the function a spawn names in a function that isn't compiled",
         %{empty_call_graph: call_graph} do
      info = erlang_info(%{{:my_fun_2, 1} => []}, skipped: [my_fun_1: 1])

      build_beam_module(call_graph, Module60, info, IR.for_module(Module60))

      assert has_edge?(call_graph, {Module60, :my_fun_2, 1}, {Module60, :target_2, 2})
      refute has_vertex?(call_graph, {Module60, :target_1, 2})
    end

    test "adds no indirect calls of a protocol's functions", %{empty_call_graph: call_graph} do
      info = CompiledErlang.info(Protocol1, @erlang_js_dir)

      build_beam_module(call_graph, Protocol1, info, IR.for_module(Protocol1))

      assert has_vertex?(call_graph, {Protocol1, :my_fun, 1})
      assert indirect_calls(call_graph) == []
    end

    test "adds no indirect calls of the child specs of a protocol's functions, with pausable execution on",
         %{empty_call_graph: call_graph} do
      info = CompiledErlang.info(Protocol1, @erlang_js_dir)
      pausable_call_graph = %{call_graph | pausable_execution?: true}

      build_beam_module(pausable_call_graph, Protocol1, info, protocol_1_with_child_spec_ir())

      assert has_vertex?(call_graph, {Protocol1, :my_fun, 1})
      assert indirect_calls(call_graph) == []
    end

    test "adds the same edges of the OTP vertex as the IR, only with pausable execution on",
         %{module_info_plt: module_info_plt} do
      start_call_graph = fn ->
        start(
          beam_elixir_modules: MapSet.new([Module61]),
          erlang_info_plt: PLT.start(),
          module_info_plt: module_info_plt
        )
      end

      info = CompiledErlang.info(Module61, @erlang_js_dir)

      pausable_call_graph = %{start_call_graph.() | pausable_execution?: true}
      build_beam_module(pausable_call_graph, Module61, info, nil)

      ir_edges = otp_edges(otp_call_graph_fixture(), Module61)
      assert otp_edges(pausable_call_graph, Module61) == ir_edges

      plain_call_graph = %{start_call_graph.() | pausable_execution?: false}
      build_beam_module(plain_call_graph, Module61, info, nil)

      assert otp_edges(plain_call_graph, Module61) == []
    end
  end

  describe "build_reach/3" do
    test "asks for each reached Erlang module with no entry once" do
      modules = %{
        ReachTest.Page =>
          {%{page?: true, layout_module: ReachTest.Layout},
           [{:template, 0, [{:my_module, :run, 0}, {:known_module, :run, 0}, :atom_module]}]},
        ReachTest.Layout => {%{component?: true}, [{:template, 0, []}]}
      }

      erlang_infos = %{
        my_module:
          erlang_info(%{
            {:run, 0} => [
              :callback,
              {:option, :pretty_print},
              {:option_by_name, :unknown_feature},
              {:other_module, :run, 0},
              {:records, :rec_module}
            ]
          }),
        other_module: erlang_info(%{{:run, 0} => [{:my_module, :run, 0}]}),
        rec_module: erlang_info(%{}, records?: true)
      }

      erlang_info_plt = PLT.put(PLT.start(), :known_module, erlang_info(%{}))

      call_graph =
        start(
          erlang_info_plt: erlang_info_plt,
          module_info_plt: reach_module_info_plt(modules)
        )

      reach_build(call_graph, modules, [ReachTest.Page])

      build = fn asked_modules ->
        {elixir_modules, erlang_modules} = Enum.split_with(asked_modules, &Reflection.alias?/1)
        reach_build(call_graph, modules, elixir_modules)

        for module <- erlang_modules do
          # The runtime's own entries reach modules too, which this test gives no functions.
          info = Map.get(erlang_infos, module, erlang_info(%{}))
          build_beam_module(call_graph, module, info, nil)
          PLT.put(erlang_info_plt, module, info)
        end
      end

      built_modules =
        build_reach(call_graph, narrow_diff_fixture([ReachTest.Page], [], []), build)

      assert Enum.uniq(built_modules) == built_modules

      assert :my_module in built_modules
      assert :other_module in built_modules
      assert :rec_module in built_modules

      refute :known_module in built_modules
      refute :atom_module in built_modules
      refute :"$callback_call" in built_modules
      refute :"$option" in built_modules
      refute :"$option_by_name" in built_modules

      reached_vertices = reach_state(call_graph).reached_vertices
      assert {:other_module, :run, 0} in reached_vertices
      assert records_vertex(:rec_module) in reached_vertices
    end

    test "asks for a server module written in Erlang by its OTP vertex, not by its name" do
      modules = %{
        ReachTest.Page =>
          {%{page?: true, layout_module: ReachTest.Layout},
           [{:template, 0, [otp_vertex(:my_server), :named_server]}]},
        ReachTest.Layout => {%{component?: true}, [{:template, 0, []}]}
      }

      server_info = erlang_info(%{{:init, 1} => []}, otp_callbacks: [init: 1])

      call_graph = %{
        start(erlang_info_plt: PLT.start(), module_info_plt: reach_module_info_plt(modules))
        | pausable_execution?: true
      }

      reach_build(call_graph, modules, [ReachTest.Page])

      build = fn asked_modules ->
        {elixir_modules, erlang_modules} = Enum.split_with(asked_modules, &Reflection.alias?/1)
        reach_build(call_graph, modules, elixir_modules)

        for module <- erlang_modules do
          info =
            if module in [:my_server, :named_server], do: server_info, else: erlang_info(%{})

          build_beam_module(call_graph, module, info, nil)
          PLT.put(call_graph.erlang_info_plt, module, info)
        end
      end

      built_modules =
        build_reach(call_graph, narrow_diff_fixture([ReachTest.Page], [], []), build)

      assert Enum.count(built_modules, &(&1 == :my_server)) == 1
      refute :named_server in built_modules

      reached_vertices = reach_state(call_graph).reached_vertices
      assert {:my_server, :init, 1} in reached_vertices
      refute {:named_server, :init, 1} in reached_vertices
    end

    test "asks once for a BEAM-built Elixir module whose BEAM file is gone" do
      modules = %{
        ReachTest.Page =>
          {%{page?: true, layout_module: ReachTest.Layout},
           [{:template, 0, [{ReachTest.Gone, :run, 0}]}]},
        ReachTest.Layout => {%{component?: true}, [{:template, 0, []}]},
        ReachTest.Gone => {%{}, [{:run, 0, []}]}
      }

      call_graph =
        start(
          beam_elixir_modules: MapSet.new([ReachTest.Gone]),
          erlang_info_plt: PLT.start(),
          module_info_plt: reach_module_info_plt(modules)
        )

      reach_build(call_graph, modules, [ReachTest.Page])

      {:ok, asked_modules} = Agent.start_link(fn -> [] end)

      build = fn modules_to_build ->
        Agent.update(asked_modules, &(&1 ++ modules_to_build))

        if length(Agent.get(asked_modules, & &1)) > 1_000 do
          raise "the walk keeps asking for #{inspect(modules_to_build)}"
        end

        {beam_modules, ir_modules} =
          Enum.split_with(
            modules_to_build,
            &(not Reflection.alias?(&1) or &1 == ReachTest.Gone)
          )

        reach_build(call_graph, modules, ir_modules)

        for module <- beam_modules do
          info =
            if module == ReachTest.Gone,
              do: %{erlang_info(%{}) | digest: :missing},
              else: erlang_info(%{})

          build_beam_module(call_graph, module, info, nil)
          PLT.put(call_graph.erlang_info_plt, module, info)
        end
      end

      build_reach(call_graph, narrow_diff_fixture([ReachTest.Page], [], []), build)

      asked_gone_modules =
        asked_modules
        |> Agent.get(& &1)
        |> Enum.filter(&(&1 == ReachTest.Gone))

      assert asked_gone_modules == [ReachTest.Gone]
      refute ReachTest.Gone in modules(call_graph)
    end

    test "asks for no Erlang module with no Erlang info PLT" do
      modules =
        Map.put(
          reach_modules(),
          ReachTest.CallerHelper,
          {%{}, [{:fun, 0, [{:my_module, :run, 0}]}]}
        )

      {_call_graph, built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])

      assert ReachTest.CallerHelper in built_modules
      assert Enum.all?(built_modules, &Reflection.alias?/1)
    end

    test "asks for the Erlang module of a runtime entry that is no vertex" do
      modules = reach_modules()

      call_graph =
        start(erlang_info_plt: PLT.start(), module_info_plt: reach_module_info_plt(modules))

      entry = {:code, :ensure_loaded, 1}
      assert entry in list_runtime_entry_mfas()

      {:ok, asked_modules} = Agent.start_link(fn -> [] end)

      build = fn modules_to_build ->
        Agent.update(asked_modules, &(&1 ++ modules_to_build))

        for module <- modules_to_build, not Reflection.alias?(module) do
          PLT.put(call_graph.erlang_info_plt, module, erlang_info(%{}))
        end
      end

      refute has_vertex?(call_graph, entry)
      build_reach(call_graph, narrow_diff_fixture([], [], []), build)

      asked_code_modules =
        asked_modules
        |> Agent.get(& &1)
        |> Enum.filter(&(&1 == :code))

      assert asked_code_modules == [:code]
    end

    # Both are listed without the manually ported functions, as the compile lists them.
    test "the walk's graph lists every fixture page and the runtime as the full graph does", %{
      full_call_graph: full_call_graph,
      ir_plt: ir_plt,
      module_info_plt: module_info_plt
    } do
      pages = Reflection.list_pages()
      broadcast_callers = PLT.keys(module_info_plt, %{broadcast_caller?: true})
      roots = Enum.uniq(pages ++ broadcast_callers)

      call_graph = start(module_info_plt: module_info_plt)
      Enum.each(roots, &build_for_module(call_graph, ir_plt, &1))
      add_non_discoverable_edges(call_graph)

      build_reach(call_graph, narrow_diff_fixture(roots, [], []), fn modules ->
        Enum.each(modules, &build_for_module(call_graph, ir_plt, &1))
      end)

      listed_call_graph =
        call_graph
        |> clone()
        |> remove_manually_ported_mfas()

      full_listed_call_graph =
        full_call_graph
        |> clone()
        |> remove_manually_ported_mfas()

      assert list_runtime_mfas(listed_call_graph) == list_runtime_mfas(full_listed_call_graph)

      graph = get_graph(listed_call_graph)
      full_graph = get_graph(full_listed_call_graph)

      for page <- pages do
        assert list_page_mfas(graph, page, PLT.start(), module_info_plt) ==
                 list_page_mfas(full_graph, page, PLT.start(), module_info_plt)
      end

      reached_modules = modules(call_graph)
      all_modules = modules(full_call_graph)

      assert MapSet.size(reached_modules) < MapSet.size(all_modules)
    end

    test "the walk's graph lists the page and the runtime as the full graph does" do
      modules = reach_modules()
      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])
      full_call_graph = reach_full(modules)
      module_info_plt = call_graph.module_info_plt

      assert list_page_mfas(get_graph(call_graph), ReachTest.Page, PLT.start(), module_info_plt) ==
               list_page_mfas(
                 get_graph(full_call_graph),
                 ReachTest.Page,
                 PLT.start(),
                 module_info_plt
               )

      assert list_runtime_mfas(call_graph) == list_runtime_mfas(full_call_graph)
    end

    test "builds what the pages, their server callbacks and the broadcast callers reach" do
      {call_graph, built_modules} =
        reach_cold(reach_modules(), [ReachTest.Page, ReachTest.Caller])

      assert Enum.sort(built_modules) ==
               Enum.sort([
                 ReachTest.CallerHelper,
                 ReachTest.ImplHelper,
                 ReachTest.Layout,
                 ReachTest.Named,
                 ReachTest.NamedHelper,
                 ReachTest.Proto,
                 ReachTest.Proto.TypeA,
                 ReachTest.Server,
                 ReachTest.TypeA
               ])

      assert modules(call_graph) ==
               MapSet.new([ReachTest.Caller, ReachTest.Page | built_modules])
    end

    test "doesn't build an implementation whose type is not reached" do
      {call_graph, _built_modules} =
        reach_cold(reach_modules(), [ReachTest.Page, ReachTest.Caller])

      refute ReachTest.Proto.TypeB in modules(call_graph)
    end

    test "doesn't build a plain module named only as a value" do
      {call_graph, _built_modules} =
        reach_cold(reach_modules(), [ReachTest.Page, ReachTest.Caller])

      refute ReachTest.Plain in modules(call_graph)
      refute ReachTest.Unreached in modules(call_graph)
    end

    test "builds a module with OTP callbacks named only as a value, with pausable execution on" do
      {call_graph, built_modules} =
        reach_cold(reach_modules_with_server(), [ReachTest.Page], true)

      assert ReachTest.GenServer in built_modules
      assert ReachTest.ServerHelper in built_modules
      assert {ReachTest.GenServer, :init, 1} in reach_state(call_graph).reached_vertices
    end

    test "doesn't build a module with OTP callbacks named only as a value, with pausable execution off" do
      {call_graph, _built_modules} = reach_cold(reach_modules_with_server(), [ReachTest.Page])

      refute ReachTest.GenServer in modules(call_graph)
      refute ReachTest.ServerHelper in modules(call_graph)
    end

    # The template calls a function after it names the module, since a module that a function returns is
    # taken for a supervisor's child.
    test "doesn't build a module with child_spec/1 and no OTP callbacks named only as a value" do
      modules =
        Map.merge(reach_modules_with_server(), %{
          ReachTest.GenServer =>
            {%{otp_callbacks: [], child_spec?: true}, [{:child_spec, 1, []}]},
          ReachTest.Page =>
            {%{page?: true, layout_module: ReachTest.Layout},
             [{:template, 0, [ReachTest.GenServer, {ReachTest.ServerHelper, :fun, 0}]}]}
        })

      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page], true)

      refute ReachTest.GenServer in modules(call_graph)
    end

    test "builds the module of a reached OTP vertex only when OTP calls something on it" do
      modules =
        Map.merge(reach_modules(), %{
          ReachTest.Child => {%{otp_callbacks: [], child_spec?: true}, [{:child_spec, 1, []}]},
          ReachTest.Page =>
            {%{page?: true, layout_module: ReachTest.Layout},
             [{:template, 0, [otp_vertex(ReachTest.Child), otp_vertex(ReachTest.Plain)]}]}
        })

      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page], true)

      assert ReachTest.Child in modules(call_graph)
      assert {ReachTest.Child, :child_spec, 1} in reach_state(call_graph).reached_vertices
      refute ReachTest.Plain in modules(call_graph)
    end

    test "a callback an edit adds to a built module is reached" do
      modules = reach_modules_with_server()
      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page], true)

      edited_modules =
        Map.put(
          modules,
          ReachTest.GenServer,
          {%{otp_callbacks: [handle_cast: 2, init: 1], child_spec?: true},
           [
             {:child_spec, 1, []},
             {:handle_cast, 2, [{ReachTest.Late, :fun, 0}]},
             {:init, 1, [{ReachTest.ServerHelper, :fun, 0}]}
           ]}
        )

      {edited_info, _functions} = edited_modules[ReachTest.GenServer]
      PLT.put(call_graph.module_info_plt, ReachTest.GenServer, edited_info)

      ir_plt =
        PLT.put(PLT.start(), ReachTest.GenServer, reach_ir(edited_modules, ReachTest.GenServer))

      diff = narrow_diff(call_graph, narrow_diff_fixture([], [ReachTest.GenServer], []))
      patch(call_graph, ir_plt, diff)

      assert build_reach(call_graph, diff, &reach_build(call_graph, edited_modules, &1)) ==
               [ReachTest.Late]

      assert {ReachTest.GenServer, :handle_cast, 2} in reach_state(call_graph).reached_vertices
    end

    test "a module named only as a value is built once an edit gives it OTP callbacks" do
      modules = reach_modules_with_server()

      modules_before =
        Map.put(modules, ReachTest.GenServer, {%{otp_callbacks: []}, [{:init, 1, []}]})

      {call_graph, _built_modules} = reach_cold(modules_before, [ReachTest.Page], true)
      refute ReachTest.GenServer in modules(call_graph)

      {edited_info, _functions} = modules[ReachTest.GenServer]
      PLT.put(call_graph.module_info_plt, ReachTest.GenServer, edited_info)

      ir_plt = PLT.put(PLT.start(), ReachTest.GenServer, reach_ir(modules, ReachTest.GenServer))
      diff = narrow_diff(call_graph, narrow_diff_fixture([], [ReachTest.GenServer], []))
      patch(call_graph, ir_plt, diff)

      assert build_reach(call_graph, diff, &reach_build(call_graph, modules, &1)) ==
               [ReachTest.ServerHelper]
    end

    test "builds an implementation of a protocol only when client code calls the protocol" do
      callees = [{ReachTest.Proto, :fun, 1}, {ReachTest.TypeA, :__struct__, 0}]

      {server_call_graph, _built_modules} =
        callees
        |> reach_modules_with_server_calls()
        |> reach_cold([ReachTest.Page])

      assert {ReachTest.Proto, :fun, 1} in reach_state(server_call_graph).server_vertices
      refute ReachTest.Proto in modules(server_call_graph)
      refute ReachTest.Proto.TypeA in modules(server_call_graph)
      refute ReachTest.ImplHelper in modules(server_call_graph)

      {client_call_graph, _built_modules} =
        []
        |> reach_modules_with_server_calls(callees)
        |> reach_cold([ReachTest.Page])

      assert ReachTest.Proto in modules(client_call_graph)
      assert ReachTest.Proto.TypeA in modules(client_call_graph)
      assert ReachTest.ImplHelper in modules(client_call_graph)
    end

    test "builds a module with OTP callbacks named only as a value only when client code names it" do
      build_modules = fn server_callees, template_callees ->
        modules =
          Map.merge(
            reach_modules_with_server(),
            server_callees
            |> reach_modules_with_server_calls(template_callees)
            |> Map.take([ReachTest.Page, ReachTest.Server])
          )

        {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page], true)
        modules(call_graph)
      end

      server_modules = build_modules.([ReachTest.GenServer], [])
      refute ReachTest.GenServer in server_modules
      refute ReachTest.ServerHelper in server_modules

      client_modules = build_modules.([], [ReachTest.GenServer])
      assert ReachTest.GenServer in client_modules
      assert ReachTest.ServerHelper in client_modules
    end

    test "builds a component only server code names with what its client and server code call" do
      {call_graph, _built_modules} =
        [ReachTest.Named]
        |> reach_modules_with_component()
        |> reach_cold([ReachTest.Page])

      assert ReachTest.NamedHelper in modules(call_graph)
      assert ReachTest.Late in modules(call_graph)

      reach = reach_state(call_graph)
      assert {ReachTest.NamedHelper, :fun, 0} in reach.reached_vertices
      assert {ReachTest.Late, :fun, 0} in reach.server_vertices
      refute {ReachTest.Late, :fun, 0} in reach.reached_vertices
    end

    test "builds a component only server code calls a function of with what its client and server code call" do
      {call_graph, _built_modules} =
        [{ReachTest.Named, :fun, 0}]
        |> reach_modules_with_component()
        |> reach_cold([ReachTest.Page])

      reach = reach_state(call_graph)
      assert {ReachTest.NamedHelper, :fun, 0} in reach.reached_vertices
      assert {ReachTest.Late, :fun, 0} in reach.server_vertices

      assert ReachTest.NamedHelper in modules(call_graph)
      assert ReachTest.Late in modules(call_graph)
    end

    test "builds the implementation client code can dispatch to for a struct type only server code builds" do
      modules =
        reach_modules_with_server_calls(
          [{ReachTest.TypeA, :__struct__, 0}],
          [{ReachTest.Proto, :fun, 1}]
        )

      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page])

      assert ReachTest.Proto.TypeA in modules(call_graph)
      assert {ReachTest.ImplHelper, :fun, 0} in reach_state(call_graph).reached_vertices
      refute ReachTest.Proto.TypeB in modules(call_graph)
    end

    test "walks the broadcast callers as server code" do
      {call_graph, _built_modules} =
        reach_cold(reach_modules(), [ReachTest.Page, ReachTest.Caller])

      reach = reach_state(call_graph)

      assert ReachTest.CallerHelper in modules(call_graph)

      for vertex <- [{ReachTest.Caller, :notify, 0}, {ReachTest.CallerHelper, :fun, 0}] do
        assert vertex in reach.server_vertices
        refute vertex in reach.reached_vertices
      end
    end

    test "an edit that makes client code call what only server code reached builds what a cold walk does" do
      server_callees = [
        ReachTest.GenServer,
        {ReachTest.Proto, :fun, 1},
        {ReachTest.TypeA, :__struct__, 0},
        {ReachTest.Plain, :fun, 0}
      ]

      template_callees = [
        ReachTest.GenServer,
        {ReachTest.Proto, :fun, 1},
        {ReachTest.Plain, :fun, 0}
      ]

      server_module =
        Map.take(reach_modules_with_server(), [ReachTest.GenServer, ReachTest.ServerHelper])

      modules =
        server_callees
        |> reach_modules_with_server_calls()
        |> Map.merge(server_module)

      edited_modules =
        server_callees
        |> reach_modules_with_server_calls(template_callees)
        |> Map.merge(server_module)

      {call_graph, _built_modules} =
        reach_cold(modules, [ReachTest.Page, ReachTest.Caller], true)

      refute {ReachTest.Unreached, :fun, 0} in reach_state(call_graph).reached_vertices

      built_modules = reach_edit(call_graph, edited_modules, [ReachTest.Page])

      assert Enum.sort(built_modules) == [
               ReachTest.GenServer,
               ReachTest.ImplHelper,
               ReachTest.Proto,
               ReachTest.Proto.TypeA,
               ReachTest.ServerHelper
             ]

      assert {ReachTest.Unreached, :fun, 0} in reach_state(call_graph).reached_vertices
      assert_reach_covers_cold(call_graph, edited_modules, true)
    end

    test "an edit that makes server code reach what only client code reached builds what a cold walk does" do
      template_callees = [
        ReachTest.Named,
        {ReachTest.Plain, :fun, 0},
        {ReachTest.Proto, :fun, 1}
      ]

      modules = reach_modules_with_server_calls([], template_callees)

      edited_modules =
        reach_modules_with_server_calls(
          [{ReachTest.TypeA, :__struct__, 0} | template_callees],
          template_callees
        )

      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])
      refute {ReachTest.Unreached, :fun, 0} in reach_state(call_graph).server_vertices

      built_modules = reach_edit(call_graph, edited_modules, [ReachTest.Server])

      assert Enum.sort(built_modules) == [
               ReachTest.ImplHelper,
               ReachTest.Proto.TypeA,
               ReachTest.TypeA
             ]

      assert {ReachTest.Unreached, :fun, 0} in reach_state(call_graph).server_vertices
      assert_reach_covers_cold(call_graph, edited_modules)
    end

    test "an edit that leaves only server code calling a protocol lists what a cold walk does" do
      callees = [
        ReachTest.Named,
        {ReachTest.Plain, :fun, 0},
        {ReachTest.Proto, :fun, 1},
        {ReachTest.TypeA, :__struct__, 0}
      ]

      modules = reach_modules_with_server_calls(callees, callees)
      edited_modules = reach_modules_with_server_calls(callees)

      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])

      assert {ReachTest.Proto, :fun, 1} in list_page_mfas_with_analysis(
               call_graph,
               ReachTest.Page
             )

      assert reach_edit(call_graph, edited_modules, [ReachTest.Page]) == []

      refute {ReachTest.Proto, :fun, 1} in list_page_mfas_with_analysis(
               call_graph,
               ReachTest.Page
             )

      assert_reach_covers_cold(call_graph, edited_modules)
    end

    test "a protocol only server code calls that becomes a plain module is built" do
      modules = reach_modules_with_server_calls([{ReachTest.Proto2, :fun, 1}])

      modules_before =
        Map.put(
          modules,
          ReachTest.Proto2,
          {%{protocol?: true, protocol_functions: [fun: 1]}, [{:fun, 1, []}]}
        )

      edited_modules =
        Map.put(modules, ReachTest.Proto2, {%{}, [{:fun, 1, [{ReachTest.Late, :fun, 0}]}]})

      {call_graph, _built_modules} =
        reach_cold(modules_before, [ReachTest.Page, ReachTest.Caller])

      refute ReachTest.Proto2 in modules(call_graph)

      assert reach_edit(call_graph, edited_modules, [ReachTest.Proto2]) == [ReachTest.Late]
      assert_reach_covers_cold(call_graph, edited_modules)
    end

    test "doesn't build what only the Elixir body of a manually ported function calls" do
      ported_mfa = {Code, :ensure_compiled, 1}
      assert ported_mfa in manually_ported_elixir_mfas()

      for modules <- [
            reach_modules_with_server_calls([], [ported_mfa]),
            reach_modules_with_server_calls([ported_mfa])
          ] do
        port_modules =
          []
          |> reach_modules_with_ported_function()
          |> Map.take([Code, ReachTest.PortHelper])

        # The module of the ported function is built for its other function.
        {call_graph, _built_modules} =
          modules
          |> Map.merge(port_modules)
          |> Map.put(ReachTest.Layout, {%{component?: true}, [{:template, 0, [{Code, :fun, 0}]}]})
          |> reach_cold([ReachTest.Page, ReachTest.Caller])

        assert has_edge?(call_graph, ported_mfa, {ReachTest.PortHelper, :fun, 0})
        refute ReachTest.PortHelper in modules(call_graph)

        reach = reach_state(call_graph)
        refute ported_mfa in reach.reached_vertices
        refute ported_mfa in reach.server_vertices
      end
    end

    test "reaches what the port of a function calls from the function's callers" do
      modules =
        []
        |> reach_modules_with_server_calls([{IO, :inspect, 3}])
        |> Map.merge(%{
          IO => {%{}, [{:inspect, 3, [{ReachTest.PortHelper, :fun, 0}]}]},
          ReachTest.PortHelper => {%{}, [{:fun, 0, []}]}
        })

      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])

      assert {:io, :put_chars, 2} in reach_state(call_graph).reached_vertices
      refute ReachTest.PortHelper in modules(call_graph)
    end

    test "builds what only a server-only function calls when server code calls it, not when client code does" do
      server_only_mfa = {Hologram.DB, :sql, 3}
      assert server_only_mfa in server_only_mfas()

      sql_modules =
        Map.take(reach_modules_with_server_only_function(), [Hologram.DB, ReachTest.SqlHelper])

      {client_call_graph, _built_modules} =
        []
        |> reach_modules_with_server_calls([server_only_mfa])
        |> Map.merge(sql_modules)
        |> reach_cold([ReachTest.Page, ReachTest.Caller])

      assert Hologram.DB in modules(client_call_graph)
      assert server_only_mfa in reach_state(client_call_graph).reached_vertices
      refute ReachTest.SqlHelper in modules(client_call_graph)

      {server_call_graph, _built_modules} =
        [server_only_mfa]
        |> reach_modules_with_server_calls()
        |> Map.merge(sql_modules)
        |> reach_cold([ReachTest.Page, ReachTest.Caller])

      assert ReachTest.SqlHelper in modules(server_call_graph)
    end

    test "keeps no list of server-only functions in the reach" do
      {call_graph, _built_modules} =
        reach_cold(reach_modules(), [ReachTest.Page, ReachTest.Caller])

      reach_keys =
        call_graph
        |> reach_state()
        |> Map.keys()
        |> Enum.sort()

      assert reach_keys == [
               :pending_gated_calls,
               :pending_impl_candidates,
               :reached_vertices,
               :server_vertices,
               :templatables,
               :types
             ]
    end

    # A runtime entry that is a manually ported function, like Kernel.inspect/2, is no vertex of the
    # walked graph, so every walk starts with it again.
    test "leaves the reach as it is on an empty diff when a runtime entry is a manually ported function" do
      modules =
        Map.put(
          reach_modules(),
          Kernel,
          {%{}, [{:inspect, 2, [{ReachTest.Unreached, :fun, 0}]}]}
        )

      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])
      reach = reach_state(call_graph)

      assert Kernel in modules(call_graph)
      refute {Kernel, :inspect, 2} in reach.reached_vertices
      refute ReachTest.Unreached in modules(call_graph)

      diff = narrow_diff_fixture([], [], [])

      assert build_reach(call_graph, diff, &reach_build(call_graph, modules, &1)) == []
      assert reach_state(call_graph) == reach
    end

    test "builds nothing on a walk with an empty diff" do
      modules = reach_modules()
      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])
      reach = reach_state(call_graph)

      diff = narrow_diff_fixture([], [], [])

      assert build_reach(call_graph, diff, &reach_build(call_graph, modules, &1)) == []
      assert reach_state(call_graph) == reach
    end

    test "an edited module is walked again from its reached functions" do
      modules = reach_modules()
      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])

      edited_modules =
        Map.put(
          modules,
          ReachTest.Server,
          {%{}, [{:load, 0, [ReachTest.Named, ReachTest.Plain, {ReachTest.Late, :fun, 0}]}]}
        )

      ir_plt = PLT.put(PLT.start(), ReachTest.Server, reach_ir(edited_modules, ReachTest.Server))
      diff = narrow_diff_fixture([], [ReachTest.Server], [])
      patch(call_graph, ir_plt, diff)

      assert build_reach(call_graph, diff, &reach_build(call_graph, edited_modules, &1)) ==
               [ReachTest.Late]

      {cold_call_graph, _built_modules} =
        reach_cold(edited_modules, [ReachTest.Page, ReachTest.Caller])

      cold_modules = modules(cold_call_graph)
      warm_modules = modules(call_graph)

      assert MapSet.subset?(cold_modules, warm_modules)

      assert MapSet.subset?(
               reach_state(cold_call_graph).reached_vertices,
               reach_state(call_graph).reached_vertices
             )
    end

    test "an added page is walked from its entries" do
      modules =
        Map.put(
          reach_modules(),
          ReachTest.Page2,
          {%{page?: true, layout_module: ReachTest.Layout},
           [{:template, 0, [{ReachTest.Late, :fun, 0}]}]}
        )

      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])

      PLT.put(call_graph.module_info_plt, ReachTest.Page2, elem(modules[ReachTest.Page2], 0))
      ir_plt = PLT.put(PLT.start(), ReachTest.Page2, reach_ir(modules, ReachTest.Page2))
      diff = narrow_diff_fixture([ReachTest.Page2], [], [])
      patch(call_graph, ir_plt, diff)

      assert build_reach(call_graph, diff, &reach_build(call_graph, modules, &1)) ==
               [ReachTest.Late]
    end

    test "an added implementation of a reached type is walked from its protocol's reached functions" do
      modules = reach_modules()
      {impl_info, _functions} = modules[ReachTest.Proto.TypeA]
      modules_before = Map.delete(modules, ReachTest.Proto.TypeA)

      {call_graph, built_modules} =
        reach_cold(modules_before, [ReachTest.Page, ReachTest.Caller])

      refute ReachTest.ImplHelper in built_modules

      PLT.put(call_graph.module_info_plt, ReachTest.Proto.TypeA, impl_info)

      ir_plt =
        PLT.put(PLT.start(), ReachTest.Proto.TypeA, reach_ir(modules, ReachTest.Proto.TypeA))

      diff = narrow_diff_fixture([ReachTest.Proto.TypeA], [], [])
      patch(call_graph, ir_plt, diff)

      assert build_reach(call_graph, diff, &reach_build(call_graph, modules, &1)) ==
               [ReachTest.ImplHelper]
    end

    test "a removed module's reached functions that code still calls stay reached" do
      modules = reach_modules()
      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])

      PLT.delete(call_graph.module_info_plt, ReachTest.NamedHelper)
      diff = narrow_diff_fixture([], [], [ReachTest.NamedHelper])
      patch(call_graph, PLT.start(), diff)

      assert build_reach(call_graph, diff, &reach_build(call_graph, modules, &1)) == []
      assert {ReachTest.NamedHelper, :fun, 0} in reach_state(call_graph).reached_vertices

      {cold_call_graph, _built_modules} =
        reach_cold(Map.delete(modules, ReachTest.NamedHelper), [ReachTest.Page, ReachTest.Caller])

      assert reach_state(call_graph) == reach_state(cold_call_graph)
    end

    test "a removed module's reached functions that no code calls any more are forgotten" do
      modules =
        reach_modules()
        |> Map.put(ReachTest.Named, {%{component?: true}, [{:template, 0, []}]})
        |> Map.delete(ReachTest.NamedHelper)

      {call_graph, _built_modules} =
        reach_cold(reach_modules(), [ReachTest.Page, ReachTest.Caller])

      assert {ReachTest.NamedHelper, :fun, 0} in reach_state(call_graph).reached_vertices

      PLT.delete(call_graph.module_info_plt, ReachTest.NamedHelper)
      ir_plt = PLT.put(PLT.start(), ReachTest.Named, reach_ir(modules, ReachTest.Named))
      diff = narrow_diff_fixture([], [ReachTest.Named], [ReachTest.NamedHelper])
      patch(call_graph, ir_plt, diff)

      assert build_reach(call_graph, diff, &reach_build(call_graph, modules, &1)) == []
      refute {ReachTest.NamedHelper, :fun, 0} in reach_state(call_graph).reached_vertices
    end

    test "a module removed and then restored is built and reached again" do
      modules = reach_modules()
      {helper_info, _functions} = modules[ReachTest.NamedHelper]
      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])

      PLT.delete(call_graph.module_info_plt, ReachTest.NamedHelper)
      removal_diff = narrow_diff_fixture([], [], [ReachTest.NamedHelper])
      patch(call_graph, PLT.start(), removal_diff)
      build_reach(call_graph, removal_diff, &reach_build(call_graph, modules, &1))

      PLT.put(call_graph.module_info_plt, ReachTest.NamedHelper, helper_info)

      ir_plt =
        PLT.put(PLT.start(), ReachTest.NamedHelper, reach_ir(modules, ReachTest.NamedHelper))

      diff = narrow_diff(call_graph, narrow_diff_fixture([ReachTest.NamedHelper], [], []))
      assert diff.added_modules == [ReachTest.NamedHelper]

      patch(call_graph, ir_plt, diff)

      assert build_reach(call_graph, diff, &reach_build(call_graph, modules, &1)) == []
      assert ReachTest.NamedHelper in modules(call_graph)

      assert {ReachTest.NamedHelper, :fun, 0} in list_page_mfas(
               get_graph(call_graph),
               ReachTest.Page,
               PLT.start(),
               call_graph.module_info_plt
             )

      {cold_call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])

      assert reach_state(call_graph) == reach_state(cold_call_graph)
      assert get_graph(call_graph) == get_graph(cold_call_graph)
    end

    test "a module added after the code that calls it is built and its calls are followed" do
      {page_info, old_page_functions} = reach_modules()[ReachTest.Page]

      page_functions =
        Enum.map(old_page_functions, fn
          {:template, 0, callees} -> {:template, 0, [{ReachTest.New, :fun, 0} | callees]}
          function -> function
        end)

      modules =
        Map.merge(reach_modules(), %{
          ReachTest.New => {%{}, [{:fun, 0, [{ReachTest.Late, :fun, 0}]}]},
          ReachTest.Page => {page_info, page_functions}
        })

      {call_graph, built_modules} =
        reach_cold(Map.delete(modules, ReachTest.New), [ReachTest.Page, ReachTest.Caller])

      refute ReachTest.New in built_modules
      refute ReachTest.Late in built_modules

      PLT.put(call_graph.module_info_plt, ReachTest.New, elem(modules[ReachTest.New], 0))
      ir_plt = PLT.put(PLT.start(), ReachTest.New, reach_ir(modules, ReachTest.New))

      diff = narrow_diff(call_graph, narrow_diff_fixture([ReachTest.New], [], []))
      assert diff.added_modules == [ReachTest.New]

      patch(call_graph, ir_plt, diff)

      assert build_reach(call_graph, diff, &reach_build(call_graph, modules, &1)) ==
               [ReachTest.Late]

      {cold_call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])

      assert reach_state(call_graph) == reach_state(cold_call_graph)
      assert get_graph(call_graph) == get_graph(cold_call_graph)
    end

    test "a reached module named as a value that becomes a component is built" do
      modules =
        Map.put(
          reach_modules(),
          ReachTest.Plain,
          {%{component?: true}, [{:template, 0, [{ReachTest.Late, :fun, 0}]}]}
        )

      {call_graph, built_modules} =
        reach_cold(reach_modules(), [ReachTest.Page, ReachTest.Caller])

      refute ReachTest.Plain in built_modules

      PLT.put(call_graph.module_info_plt, ReachTest.Plain, elem(modules[ReachTest.Plain], 0))
      ir_plt = PLT.put(PLT.start(), ReachTest.Plain, reach_ir(modules, ReachTest.Plain))

      diff = narrow_diff(call_graph, narrow_diff_fixture([], [ReachTest.Plain], []))
      assert diff.edited_modules == [ReachTest.Plain]

      patch(call_graph, ir_plt, diff)

      assert build_reach(call_graph, diff, &reach_build(call_graph, modules, &1)) ==
               [ReachTest.Late]

      {cold_call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])

      assert reach_state(call_graph) == reach_state(cold_call_graph)
      assert get_graph(call_graph) == get_graph(cold_call_graph)
    end

    test "a reached module named as a value that becomes a struct is built" do
      modules =
        Map.put(
          reach_modules(),
          ReachTest.Plain,
          {%{struct?: true}, [{:__struct__, 0, []}, {:__struct__, 1, []}]}
        )

      {call_graph, _built_modules} =
        reach_cold(reach_modules(), [ReachTest.Page, ReachTest.Caller])

      PLT.put(call_graph.module_info_plt, ReachTest.Plain, elem(modules[ReachTest.Plain], 0))
      ir_plt = PLT.put(PLT.start(), ReachTest.Plain, reach_ir(modules, ReachTest.Plain))

      diff = narrow_diff(call_graph, narrow_diff_fixture([], [ReachTest.Plain], []))
      assert diff.edited_modules == [ReachTest.Plain]

      patch(call_graph, ir_plt, diff)

      assert build_reach(call_graph, diff, &reach_build(call_graph, modules, &1)) == []
      assert ReachTest.Plain in modules(call_graph)

      {cold_call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])

      assert reach_state(call_graph) == reach_state(cold_call_graph)
      assert get_graph(call_graph) == get_graph(cold_call_graph)
    end

    test "a reached module named as a value that stays a plain module is not built" do
      modules =
        Map.put(reach_modules(), ReachTest.Plain, {%{}, [{:fun, 0, [{ReachTest.Late, :fun, 0}]}]})

      {call_graph, _built_modules} =
        reach_cold(reach_modules(), [ReachTest.Page, ReachTest.Caller])

      diff = narrow_diff(call_graph, narrow_diff_fixture([], [ReachTest.Plain], []))
      assert diff.edited_modules == []

      ir_plt = PLT.put(PLT.start(), ReachTest.Plain, reach_ir(modules, ReachTest.Plain))
      patch(call_graph, ir_plt, diff)

      assert build_reach(call_graph, diff, &reach_build(call_graph, modules, &1)) == []
      refute ReachTest.Plain in modules(call_graph)
    end

    test "a gated function is built and reached once some code can need it" do
      light =
        reach_modules_with_format([@light_format], [{ReachTest.Late, :fun, 0}])

      # The page still makes its light call, since a grown reach keeps what an edit stops calling.
      heavy =
        reach_modules_with_format(
          [@light_format, @heavy_format],
          [{ReachTest.Late, :fun, 0}]
        )

      roots = [ReachTest.Page, ReachTest.Caller]

      {call_graph, built_modules} = reach_cold(light, roots)
      assert :io_lib_format in built_modules
      refute :io_lib_pretty in built_modules
      assert MapSet.size(reach_state(call_graph).pending_gated_calls) == 1

      ir_plt = PLT.put(PLT.start(), ReachTest.Page, reach_ir(heavy, ReachTest.Page))
      diff = narrow_diff_fixture([], [ReachTest.Page], [])
      patch(call_graph, ir_plt, diff)

      grown_modules = build_reach(call_graph, diff, &reach_build(call_graph, heavy, &1))
      assert Enum.sort(grown_modules) == [ReachTest.Late, :io_lib_pretty]

      {cold_call_graph, _built_modules} = reach_cold(heavy, roots)

      assert reach_state(call_graph) == reach_state(cold_call_graph)
      assert get_graph(call_graph) == get_graph(cold_call_graph)
    end

    test "a gated call of an edited Erlang module is followed once some code can need it" do
      modules = %{
        ReachTest.Page =>
          {%{page?: true, layout_module: ReachTest.Layout},
           [{:template, 0, [{:my_module, :run, 0}, {:io_lib_format, :print, 12}]}]},
        ReachTest.Layout => {%{component?: true}, [{:template, 0, []}]}
      }

      print_info = &erlang_info(%{{:print, 12} => [{:io_lib_pretty, :print, 2} | &1]})

      light_infos = %{
        my_module: erlang_info(%{{:run, 0} => []}),
        io_lib_format: print_info.([]),
        io_lib_pretty: erlang_info(%{{:print, 2} => []})
      }

      edited_infos = %{light_infos | io_lib_format: print_info.([{:my_module, :run, 0}])}

      heavy_infos = %{
        edited_infos
        | my_module: erlang_info(%{{:run, 0} => [{:option, :pretty_print}]})
      }

      build_modules = fn call_graph, infos, asked_modules ->
        {elixir_modules, erlang_modules} = Enum.split_with(asked_modules, &Reflection.alias?/1)
        reach_build(call_graph, modules, elixir_modules)

        for module <- erlang_modules do
          info = Map.get(infos, module, erlang_info(%{}))
          build_beam_module(call_graph, module, info, nil)
          PLT.put(call_graph.erlang_info_plt, module, info)
        end
      end

      build_cold = fn infos ->
        call_graph =
          start(erlang_info_plt: PLT.start(), module_info_plt: reach_module_info_plt(modules))

        reach_build(call_graph, modules, [ReachTest.Page])
        diff = narrow_diff_fixture([ReachTest.Page], [], [])
        {call_graph, build_reach(call_graph, diff, &build_modules.(call_graph, infos, &1))}
      end

      edit = fn call_graph, module, infos ->
        patch_erlang_modules(call_graph, PLT.start(), %{module => infos[module]})
        diff = narrow_diff_fixture([], [module], [])
        build_reach(call_graph, diff, &build_modules.(call_graph, infos, &1))
      end

      {call_graph, built_modules} = build_cold.(light_infos)
      assert :io_lib_format in built_modules
      refute :io_lib_pretty in built_modules

      assert edit.(call_graph, :io_lib_format, edited_infos) == []
      assert MapSet.size(reach_state(call_graph).pending_gated_calls) == 1

      assert edit.(call_graph, :my_module, heavy_infos) == [:io_lib_pretty]

      {cold_call_graph, _built_modules} = build_cold.(heavy_infos)
      assert reach_state(call_graph) == reach_state(cold_call_graph)
      assert get_graph(call_graph) == get_graph(cold_call_graph)
    end

    test "a page listing leaves out a gated function no code needs any more" do
      heavy =
        reach_modules_with_format([@heavy_format], [{ReachTest.Late, :fun, 0}])

      light =
        reach_modules_with_format([@light_format], [{ReachTest.Late, :fun, 0}])

      roots = [ReachTest.Page, ReachTest.Caller]

      {call_graph, _built_modules} = reach_cold(heavy, roots)
      assert {ReachTest.Late, :fun, 0} in list_page_mfas_with_analysis(call_graph, ReachTest.Page)

      ir_plt = PLT.put(PLT.start(), ReachTest.Page, reach_ir(light, ReachTest.Page))
      diff = narrow_diff_fixture([], [ReachTest.Page], [])
      patch(call_graph, ir_plt, diff)
      assert build_reach(call_graph, diff, &reach_build(call_graph, light, &1)) == []

      {cold_call_graph, _built_modules} = reach_cold(light, roots)

      assert list_page_mfas_with_analysis(call_graph, ReachTest.Page) ==
               list_page_mfas_with_analysis(cold_call_graph, ReachTest.Page)
    end

    test "a pending gated call of an edited module that no longer makes it is forgotten" do
      modules = reach_modules_with_format([@light_format])
      roots = [ReachTest.Page, ReachTest.Caller]

      edited_modules =
        Map.put(
          modules,
          :io_lib_format,
          {%{}, [{:print, 12, []}]}
        )

      {call_graph, _built_modules} = reach_cold(modules, roots)

      edited_info = reach_erlang_info(edited_modules, :io_lib_format)
      patch_erlang_modules(call_graph, PLT.start(), %{io_lib_format: edited_info})
      diff = narrow_diff_fixture([], [:io_lib_format], [])
      build_reach(call_graph, diff, &reach_build(call_graph, edited_modules, &1))

      {cold_call_graph, _built_modules} = reach_cold(edited_modules, roots)

      assert reach_state(call_graph).pending_gated_calls == MapSet.new()
      assert reach_state(call_graph) == reach_state(cold_call_graph)
    end

    test "the reach survives a dump and a load" do
      modules = reach_modules_with_format([@light_format])
      {call_graph, _built_modules} = reach_cold(modules, [ReachTest.Page, ReachTest.Caller])
      assert MapSet.size(reach_state(call_graph).pending_gated_calls) == 1

      dump_dir = Path.join([@tmp_dir, "tests", "compiler", "call_graph", "build_reach_3"])
      clean_dir(dump_dir)
      dump_path = Path.join(dump_dir, Reflection.call_graph_dump_file_name())
      dump(call_graph, dump_path)

      loaded_call_graph = start(module_info_plt: call_graph.module_info_plt)
      assert load(loaded_call_graph, dump_path) == :ok
      assert reach_state(loaded_call_graph) == reach_state(call_graph)

      diff = narrow_diff_fixture([], [], [])

      assert build_reach(loaded_call_graph, diff, &reach_build(loaded_call_graph, modules, &1)) ==
               []
    end
  end

  describe "build_waiting_graph/2" do
    test "holds the waiting and copy functions and the calls between them" do
      mfa_sets = %{
        async_mfas: MapSet.new([{MyModule, :action, 3}, {Task, :await, 1}]),
        copy_mfas: MapSet.new([{MyModule, :helper, 1}, {OtherModule, :fun, 2}]),
        pausable_mfas: MapSet.new()
      }

      waiting_graph =
        start()
        |> add_edge({MyModule, :action, 3}, {Task, :await, 1})
        |> add_edge({MyModule, :action, 3}, {MyModule, :helper, 1})
        |> add_edge({MyModule, :helper, 1}, {OtherModule, :fun, 2})
        |> add_edge({MyModule, :action, 3}, {MyModule, :plain, 0})
        |> add_edge({MyModule, :plain, 0}, {OtherModule, :fun, 2})
        |> build_waiting_graph(mfa_sets)

      assert Digraph.sorted_vertices(waiting_graph) ==
               Enum.sort([
                 {MyModule, :action, 3},
                 {MyModule, :helper, 1},
                 {OtherModule, :fun, 2},
                 {Task, :await, 1}
               ])

      assert Digraph.sorted_edges(waiting_graph) ==
               Enum.sort([
                 {{MyModule, :action, 3}, {Task, :await, 1}},
                 {{MyModule, :action, 3}, {MyModule, :helper, 1}},
                 {{MyModule, :helper, 1}, {OtherModule, :fun, 2}}
               ])
    end

    test "leads through gated calls" do
      from = {OtherModule, :gate, 1}
      to = {GatedModule, :gated, 1}
      gated_call = gated_call_vertex(:pretty_print, from, to)

      call_graph =
        start()
        |> add_edge({MyModule, :action, 3}, {Task, :await, 1})
        |> add_edge({MyModule, :action, 3}, from)
        |> add_edge(from, gated_call)
        |> add_edge(gated_call, to)
        |> add_edge(to, callback_call_vertex())

      async_mfas = list_async_mfas(call_graph)
      copy_mfas = list_async_copy_mfas(call_graph, async_mfas)
      assert copy_mfas == MapSet.new([from, to])

      mfa_sets = %{async_mfas: async_mfas, copy_mfas: copy_mfas, pausable_mfas: MapSet.new()}
      waiting_graph = build_waiting_graph(call_graph, mfa_sets)

      assert Digraph.has_edge?(waiting_graph, from, to)
      refute Digraph.has_vertex?(waiting_graph, gated_call)

      heavy_page_mfas = [{MyModule, :action, 3}, from, to]

      assert Compiler.list_page_copy_mfas(heavy_page_mfas, mfa_sets, waiting_graph) ==
               MapSet.new([from, to])

      light_page_mfas = [{MyModule, :action, 3}, from]

      assert Compiler.list_page_copy_mfas(light_page_mfas, mfa_sets, waiting_graph) ==
               MapSet.new([from])
    end

    test "leaves out the waiting functions the graph doesn't hold" do
      mfa_sets = %{
        async_mfas: MapSet.new([{MyModule, :action, 3}, {Task, :await, 1}]),
        copy_mfas: MapSet.new([{MyModule, :helper, 1}]),
        pausable_mfas: MapSet.new()
      }

      waiting_graph =
        start()
        |> add_edge({MyModule, :action, 3}, {Task, :await, 1})
        |> build_waiting_graph(mfa_sets)

      assert Digraph.sorted_vertices(waiting_graph) ==
               Enum.sort([{MyModule, :action, 3}, {Task, :await, 1}])
    end
  end

  test "calling_vertex/1" do
    caller = {:io_lib, :format, 2}
    gated_call = gated_call_vertex(:pretty_print, caller, {:io_lib_pretty, :print, 2})

    assert calling_vertex(gated_call) == caller
    assert calling_vertex(caller) == caller
    assert calling_vertex(Module1) == Module1
  end

  test "clone/1", %{full_call_graph: call_graph} do
    call_graph = %{
      call_graph
      | beam_elixir_modules: MapSet.new([Module9]),
        erlang_info_plt: PLT.start(),
        erlang_js_dir: "my_dir",
        module_info_plt: PLT.start()
    }

    assert %CallGraph{} = call_graph_clone = clone(call_graph)
    assert call_graph_clone.beam_elixir_modules == MapSet.new([Module9])
    assert call_graph_clone.erlang_info_plt == call_graph.erlang_info_plt
    assert call_graph_clone.erlang_js_dir == "my_dir"
    assert call_graph_clone.module_info_plt == call_graph.module_info_plt

    refute call_graph_clone == call_graph
    assert get_graph(call_graph_clone) == get_graph(call_graph)
    assert modules(call_graph_clone) == modules(call_graph)
    assert Module9 in modules(call_graph_clone)
  end

  describe "dump/2" do
    setup do
      dump_dir =
        Path.join([
          @tmp_dir,
          "tests",
          "compiler",
          "call_graph",
          "dump_2",
          "nested_a",
          "nested_b"
        ])

      clean_dir(dump_dir)

      [dump_path: Path.join(dump_dir, Reflection.call_graph_dump_file_name())]
    end

    test "writes the graph, its modules and its reach, tagged with the dump version", %{
      dump_path: dump_path,
      empty_call_graph: call_graph
    } do
      graph =
        call_graph
        |> add_edge(:vertex_1, :vertex_2)
        |> get_graph()

      assert dump(call_graph, dump_path) == call_graph

      deserialized_state =
        dump_path
        |> File.read!()
        |> SerializationUtils.deserialize()

      assert {12, %{erlang_infos: erlang_infos, graph: ^graph, modules: modules, reach: reach}} =
               deserialized_state

      assert erlang_infos == %{}
      assert modules == MapSet.new()
      assert reach == reach_state(call_graph)
    end

    test "writes the modules built into the graph", %{
      dump_path: dump_path,
      empty_call_graph: call_graph
    } do
      call_graph
      |> build(IR.for_module(Module9))
      |> dump(dump_path)

      {12, %{modules: modules}} =
        dump_path
        |> File.read!()
        |> SerializationUtils.deserialize()

      assert modules == MapSet.new([Module9])
    end

    test "writes the BEAM-built Elixir modules", %{dump_path: dump_path} do
      beam_elixir_modules = MapSet.new([Module45])

      [erlang_info_plt: PLT.start(), beam_elixir_modules: beam_elixir_modules]
      |> start()
      |> dump(dump_path)

      {12, %{beam_elixir_modules: dumped_beam_elixir_modules}} =
        dump_path
        |> File.read!()
        |> SerializationUtils.deserialize()

      assert dumped_beam_elixir_modules == beam_elixir_modules
    end

    test "writes the entries of the Erlang info PLT", %{dump_path: dump_path} do
      erlang_info_plt = PLT.start()
      info = erlang_info(%{{:run, 0} => []})
      PLT.put(erlang_info_plt, :my_module, info)

      dump(start(erlang_info_plt: erlang_info_plt), dump_path)

      {12, %{erlang_infos: erlang_infos}} =
        dump_path
        |> File.read!()
        |> SerializationUtils.deserialize()

      assert erlang_infos == %{my_module: info}
    end

    test "replaces an earlier dump and leaves no temporary file", %{
      dump_path: dump_path,
      empty_call_graph: call_graph
    } do
      File.write!(dump_path, "earlier dump")

      dump(call_graph, dump_path)

      assert dump_path
             |> Path.dirname()
             |> File.ls!() == [Path.basename(dump_path)]

      assert {12, _state} =
               dump_path
               |> File.read!()
               |> SerializationUtils.deserialize()
    end
  end

  test "dynamic_dispatch_edges/0" do
    result = dynamic_dispatch_edges()

    assert is_list(result)
    assert {{Date, :new, 4}, {Calendar.ISO, :valid_date?, 3}} in result
  end

  test "edges/1", %{empty_call_graph: call_graph} do
    call_graph
    |> add_edge(:vertex_4, :vertex_5)
    |> add_vertex(:vertex_1)
    |> add_edge(:vertex_2, :vertex_3)

    result = edges(call_graph)

    assert Enum.count(result) == 2
    assert {:vertex_2, :vertex_3} in result
    assert {:vertex_4, :vertex_5} in result
  end

  describe "enclosing_function/1" do
    test "gives the function an anonymous function was written in" do
      assert enclosing_function({Module1, :"-my_fun/3-fun-0-", 4}) == {Module1, :my_fun, 3}
    end

    test "gives the function a comprehension was written in" do
      assert enclosing_function({Module1, :"-my_fun/1-lc$^0/1-0-", 2}) == {Module1, :my_fun, 1}
    end

    test "gives a function that is neither as it is" do
      assert enclosing_function({Module1, :my_fun, 1}) == {Module1, :my_fun, 1}
      assert enclosing_function({Module1, :-, 2}) == {Module1, :-, 2}
    end
  end

  describe "erlang_mfa_edges/0" do
    test "returns the calls between manually ported Erlang functions" do
      result = erlang_mfa_edges()

      assert is_list(result)
      assert {{:binary, :match, 2}, {:binary, :match, 3}} in result
      assert {{:erlang, :float_to_binary, 1}, {:erlang, :float_to_binary, 2}} in result
    end

    # Ported functions are JavaScript, so no IR analysis finds the calls between
    # them - each port names its callees in a "Deps" comment and the table above
    # carries the same calls as edges. The two are written by hand and apart, so
    # this holds them to each other: an edge the comments don't name pulls dead
    # code into every bundle reaching its source, and a comment no edge names
    # leaves the callee out of the bundle, which the caller only finds at runtime.
    test "names exactly what the ported Erlang functions declare" do
      declared_deps = list_declared_erlang_deps()

      undeclared_deps =
        Enum.reject(erlang_mfa_edges(), fn {source, target} ->
          {source, target} in declared_deps
        end)

      missing_deps =
        Enum.reject(declared_deps, fn {source, target} ->
          {source, target} in erlang_mfa_edges()
        end)

      assert undeclared_deps == []
      assert missing_deps == []
    end
  end

  test "get_graph/1", %{empty_call_graph: call_graph} do
    assert %Digraph{} = get_graph(call_graph)
  end

  test "gated_call_vertex/3" do
    from = {:io_lib_format, :print, 12}
    to = {:io_lib_pretty, :print, 2}

    assert gated_call_vertex(:pretty_print, from, to) ==
             {:gated_call, from, option_vertex(:pretty_print), to}
  end

  describe "has_edge?/3" do
    test "has the given edge", %{empty_call_graph: call_graph} do
      add_edge(call_graph, :vertex_1, :vertex_2)
      assert has_edge?(call_graph, :vertex_1, :vertex_2)
    end

    test "doesn't have the given edge", %{empty_call_graph: call_graph} do
      refute has_edge?(call_graph, :vertex_1, :vertex_2)
    end
  end

  describe "has_vertex?/2" do
    test "has the given vertex", %{empty_call_graph: call_graph} do
      add_vertex(call_graph, :vertex)
      assert has_vertex?(call_graph, :vertex)
    end

    test "doesn't have the given vertex", %{empty_call_graph: call_graph} do
      refute has_vertex?(call_graph, :vertex)
    end
  end

  describe "list_async_copy_mfas/2" do
    test "lists the Elixir functions a waiting function reaches" do
      async_mfas = MapSet.new([{MyModule, :action, 3}, {Task, :await, 1}])

      result =
        start()
        |> add_edge({MyModule, :action, 3}, {Task, :await, 1})
        |> add_edge({MyModule, :action, 3}, {MyModule, :helper, 1})
        |> add_edge({MyModule, :helper, 1}, {OtherModule, :fun, 2})
        |> add_edge({OtherModule, :fun, 2}, callback_call_vertex())
        |> list_async_copy_mfas(async_mfas)

      assert result == MapSet.new([{MyModule, :helper, 1}, {OtherModule, :fun, 2}])
    end

    test "doesn't list functions that call no callback, directly or through what they call" do
      async_mfas = MapSet.new([{MyModule, :action, 3}, {Task, :await, 1}])

      result =
        start()
        |> add_edge({MyModule, :action, 3}, {Task, :await, 1})
        |> add_edge({MyModule, :action, 3}, {MyModule, :helper, 1})
        |> add_edge({MyModule, :helper, 1}, {OtherModule, :fun, 2})
        |> add_edge({MyModule, :action, 3}, {MyModule, :mapper, 2})
        |> add_edge({MyModule, :mapper, 2}, callback_call_vertex())
        |> list_async_copy_mfas(async_mfas)

      assert result == MapSet.new([{MyModule, :mapper, 2}])
    end

    test "doesn't list Erlang functions or what only an Erlang function calls without an Erlang info PLT" do
      async_mfas = MapSet.new([{MyModule, :action, 3}, {Task, :await, 1}])

      result =
        start()
        |> add_edge({MyModule, :action, 3}, {Task, :await, 1})
        |> add_edge({MyModule, :action, 3}, {:my_module, :run, 1})
        |> add_edge({:my_module, :run, 1}, {MyModule, :helper, 1})
        |> add_edge({MyModule, :helper, 1}, callback_call_vertex())
        |> list_async_copy_mfas(async_mfas)

      assert result == MapSet.new()
    end

    test "lists a compiled Erlang function that reaches a callback call" do
      async_mfas = MapSet.new([{MyModule, :action, 3}])

      erlang_info_plt =
        PLT.put(PLT.start(), :my_module, erlang_info(%{{:caller, 1} => [], {:plain, 1} => []}))

      result =
        [erlang_info_plt: erlang_info_plt]
        |> start()
        |> add_edge({MyModule, :action, 3}, {:my_module, :caller, 1})
        |> add_edge({:my_module, :caller, 1}, callback_call_vertex())
        |> add_edge({MyModule, :action, 3}, {:my_module, :plain, 1})
        |> add_edge({:my_module, :plain, 1}, {:my_module, :helper, 0})
        |> list_async_copy_mfas(async_mfas)

      assert result == MapSet.new([{:my_module, :caller, 1}])
    end

    test "doesn't list a compiled Erlang function in the async set" do
      async_mfas = MapSet.new([{MyModule, :action, 3}, {:my_module, :caller, 1}])

      erlang_info_plt = PLT.put(PLT.start(), :my_module, erlang_info(%{{:caller, 1} => []}))

      result =
        [erlang_info_plt: erlang_info_plt]
        |> start()
        |> add_edge({MyModule, :action, 3}, {:my_module, :caller, 1})
        |> add_edge({:my_module, :caller, 1}, callback_call_vertex())
        |> list_async_copy_mfas(async_mfas)

      assert result == MapSet.new()
    end

    test "lists what a compiled Erlang function calls" do
      async_mfas = MapSet.new([{MyModule, :action, 3}])

      erlang_info_plt = PLT.put(PLT.start(), :my_module, erlang_info(%{{:run, 1} => []}))

      result =
        [erlang_info_plt: erlang_info_plt]
        |> start()
        |> add_edge({MyModule, :action, 3}, {:my_module, :run, 1})
        |> add_edge({:my_module, :run, 1}, {MyModule, :helper, 1})
        |> add_edge({MyModule, :helper, 1}, callback_call_vertex())
        |> list_async_copy_mfas(async_mfas)

      assert result == MapSet.new([{:my_module, :run, 1}, {MyModule, :helper, 1}])
    end

    test "lists what a compiled Erlang function in the async set calls" do
      async_mfas = MapSet.new([{:my_module, :run, 1}])

      erlang_info_plt = PLT.put(PLT.start(), :my_module, erlang_info(%{{:run, 1} => []}))

      result =
        [erlang_info_plt: erlang_info_plt]
        |> start()
        |> add_edge({:my_module, :run, 1}, {MyModule, :helper, 1})
        |> add_edge({MyModule, :helper, 1}, callback_call_vertex())
        |> list_async_copy_mfas(async_mfas)

      assert result == MapSet.new([{MyModule, :helper, 1}])
    end

    test "doesn't list a compiled :erlang function or what only it calls" do
      async_mfas = MapSet.new([{MyModule, :action, 3}])

      erlang_info_plt =
        PLT.put(PLT.start(), :erlang, erlang_info(%{{:caller, 1} => [], {:run, 1} => []}))

      result =
        [erlang_info_plt: erlang_info_plt]
        |> start()
        |> add_edge({MyModule, :action, 3}, {:erlang, :caller, 1})
        |> add_edge({:erlang, :caller, 1}, callback_call_vertex())
        |> add_edge({MyModule, :action, 3}, {:erlang, :run, 1})
        |> add_edge({:erlang, :run, 1}, {MyModule, :helper, 1})
        |> add_edge({MyModule, :helper, 1}, callback_call_vertex())
        |> list_async_copy_mfas(async_mfas)

      assert result == MapSet.new()
    end

    test "doesn't list a hand-ported Erlang function without an async version or what only it calls" do
      async_mfas = MapSet.new([{MyModule, :action, 3}])

      erlang_info_plt = PLT.put(PLT.start(), :my_module, erlang_info(%{{:compiled, 1} => []}))

      result =
        [erlang_info_plt: erlang_info_plt]
        |> start()
        |> add_edge({MyModule, :action, 3}, {:my_module, :hand_ported, 1})
        |> add_edge({:my_module, :hand_ported, 1}, {MyModule, :helper, 1})
        |> add_edge({MyModule, :helper, 1}, callback_call_vertex())
        |> add_edge({MyModule, :action, 3}, {MyModule, :port_caller, 1})
        |> add_edge({MyModule, :port_caller, 1}, {:my_module, :hand_ported, 1})
        |> list_async_copy_mfas(async_mfas)

      assert result == MapSet.new()
    end

    test "lists functions that call an async ported Erlang function" do
      async_mfas = MapSet.new([{MyModule, :action, 3}])

      call_graph =
        start()
        |> add_edge({MyModule, :action, 3}, {MyModule, :helper, 1})
        |> add_edge({MyModule, :helper, 1}, {:lists, :map, 2})
        |> add_non_discoverable_edges()

      assert list_async_copy_mfas(call_graph, async_mfas) == MapSet.new([{MyModule, :helper, 1}])
    end

    test "doesn't list functions that reach an async port only through an Erlang function without an async version" do
      async_mfas = MapSet.new([{MyModule, :action, 3}])

      call_graph =
        start()
        |> add_edge({MyModule, :action, 3}, {MyModule, :plain_port_caller, 1})
        |> add_edge({MyModule, :plain_port_caller, 1}, {:my_erlang_module, :fun, 1})
        |> add_edge({:my_erlang_module, :fun, 1}, {:lists, :map, 2})
        |> add_edge({MyModule, :action, 3}, {MyModule, :map_caller, 1})
        |> add_edge({MyModule, :map_caller, 1}, {:lists, :map, 2})
        |> add_non_discoverable_edges()

      assert list_async_copy_mfas(call_graph, async_mfas) ==
               MapSet.new([{MyModule, :map_caller, 1}])
    end

    test "lists functions that reach the callback only through :binary.replace/4" do
      async_mfas = MapSet.new([{MyModule, :action, 3}])

      call_graph =
        start()
        |> add_edge({MyModule, :action, 3}, {MyModule, :helper, 1})
        |> add_edge({MyModule, :helper, 1}, {:binary, :replace, 4})
        |> add_non_discoverable_edges()

      assert list_async_copy_mfas(call_graph, async_mfas) == MapSet.new([{MyModule, :helper, 1}])
    end

    test "lists a compiled Erlang function that calls an async ported Erlang function" do
      async_mfas = MapSet.new([{MyModule, :action, 3}])

      erlang_info_plt = PLT.put(PLT.start(), :binary, erlang_info(%{{:replace, 3} => []}))

      result =
        [erlang_info_plt: erlang_info_plt]
        |> start()
        |> add_edge({MyModule, :action, 3}, {:binary, :replace, 3})
        |> add_edge({:binary, :replace, 3}, {:binary, :replace, 4})
        |> add_non_discoverable_edges()
        |> list_async_copy_mfas(async_mfas)

      assert result == MapSet.new([{:binary, :replace, 3}])
    end

    test "lists functions built with an anonymous function call" do
      async_mfas = MapSet.new([{Module1, :action, 3}])
      call_graph = start()

      build(
        call_graph,
        fun_def_ir(%IR.AnonymousFunctionCall{
          function: %IR.Variable{name: :x, version: 0},
          args: []
        }),
        Module1
      )

      add_edge(call_graph, {Module1, :action, 3}, {Module1, :my_fun, 1})

      assert list_async_copy_mfas(call_graph, async_mfas) == MapSet.new([{Module1, :my_fun, 1}])
    end

    test "doesn't list functions only plain code reaches" do
      async_mfas = MapSet.new([{MyModule, :action, 3}, {Task, :await, 1}])

      result =
        start()
        |> add_edge({MyModule, :action, 3}, {Task, :await, 1})
        |> add_edge({MyModule, :action, 3}, {MyModule, :neighbour, 1})
        |> add_edge({MyModule, :neighbour, 1}, callback_call_vertex())
        |> add_edge({MyModule, :plain, 1}, {MyModule, :helper, 1})
        |> add_edge({MyModule, :helper, 1}, callback_call_vertex())
        |> list_async_copy_mfas(async_mfas)

      assert result == MapSet.new([{MyModule, :neighbour, 1}])
    end

    test "doesn't list the waiting functions" do
      async_mfas =
        MapSet.new([{MyModule, :action, 3}, {MyModule, :fetch, 1}, {Task, :await, 1}])

      result =
        start()
        |> add_edge({MyModule, :action, 3}, {MyModule, :fetch, 1})
        |> add_edge({MyModule, :fetch, 1}, {Task, :await, 1})
        |> add_edge({MyModule, :fetch, 1}, callback_call_vertex())
        |> add_edge({MyModule, :action, 3}, {MyModule, :neighbour, 1})
        |> add_edge({MyModule, :neighbour, 1}, callback_call_vertex())
        |> list_async_copy_mfas(async_mfas)

      assert result == MapSet.new([{MyModule, :neighbour, 1}])
    end

    test "doesn't list hand-ported Erlang functions" do
      async_mfas = MapSet.new([{MyModule, :action, 3}])

      result =
        start()
        |> add_edge({MyModule, :action, 3}, {:lists, :map, 2})
        |> add_edge({MyModule, :action, 3}, {MyModule, :neighbour, 1})
        |> add_edge({MyModule, :neighbour, 1}, callback_call_vertex())
        |> add_non_discoverable_edges()
        |> list_async_copy_mfas(async_mfas)

      assert result == MapSet.new([{MyModule, :neighbour, 1}])
    end

    test "doesn't list manually ported functions" do
      async_mfas = MapSet.new([{MyModule, :action, 3}])

      result =
        start()
        |> add_edge({MyModule, :action, 3}, {IO, :warn_once, 3})
        |> add_edge({IO, :warn_once, 3}, callback_call_vertex())
        |> add_edge({MyModule, :action, 3}, {MyModule, :neighbour, 1})
        |> add_edge({MyModule, :neighbour, 1}, callback_call_vertex())
        |> list_async_copy_mfas(async_mfas)

      assert {IO, :warn_once, 3} in manually_ported_elixir_mfas()
      assert result == MapSet.new([{MyModule, :neighbour, 1}])
    end

    test "doesn't list a function that reaches a callback call only through a manually ported function" do
      async_mfas = MapSet.new([{MyModule, :action, 3}])

      result =
        start()
        |> add_edge({MyModule, :action, 3}, {MyModule, :helper, 1})
        |> add_edge({MyModule, :helper, 1}, {IO, :inspect, 3})
        |> add_edge({IO, :inspect, 3}, callback_call_vertex())
        |> add_edge({MyModule, :action, 3}, {MyModule, :neighbour, 1})
        |> add_edge({MyModule, :neighbour, 1}, callback_call_vertex())
        |> list_async_copy_mfas(async_mfas)

      assert {IO, :inspect, 3} in manually_ported_elixir_mfas()
      assert result == MapSet.new([{MyModule, :neighbour, 1}])
    end

    test "doesn't list what only a manually ported function calls" do
      async_mfas = MapSet.new([{MyModule, :action, 3}])

      result =
        start()
        |> add_edge({MyModule, :action, 3}, {IO, :inspect, 3})
        |> add_edge({IO, :inspect, 3}, {MyModule, :helper, 1})
        |> add_edge({MyModule, :helper, 1}, callback_call_vertex())
        |> add_edge({MyModule, :action, 3}, {MyModule, :neighbour, 1})
        |> add_edge({MyModule, :neighbour, 1}, callback_call_vertex())
        |> list_async_copy_mfas(async_mfas)

      assert {IO, :inspect, 3} in manually_ported_elixir_mfas()
      assert result == MapSet.new([{MyModule, :neighbour, 1}])
    end

    test "doesn't list what only the Elixir body of Task.await/1 calls" do
      async_mfas = MapSet.new([{MyModule, :action, 3}, {Task, :await, 1}])

      result =
        start()
        |> add_edge({MyModule, :action, 3}, {Task, :await, 1})
        |> add_edge({Task, :await, 1}, {Task, :await, 2})
        |> add_edge({Task, :await, 2}, callback_call_vertex())
        |> list_async_copy_mfas(async_mfas)

      assert result == MapSet.new()
    end

    test "doesn't list server-only functions" do
      async_mfas = MapSet.new([{MyModule, :action, 3}])

      result =
        start()
        |> add_edge({MyModule, :action, 3}, {Hologram.DB, :sql, 3})
        |> add_edge({Hologram.DB, :sql, 3}, callback_call_vertex())
        |> add_edge({MyModule, :action, 3}, {MyModule, :neighbour, 1})
        |> add_edge({MyModule, :neighbour, 1}, callback_call_vertex())
        |> list_async_copy_mfas(async_mfas)

      assert {Hologram.DB, :sql, 3} in server_only_mfas()
      assert result == MapSet.new([{MyModule, :neighbour, 1}])
    end

    test "doesn't list a function that reaches a callback call only through a server-only function" do
      async_mfas = MapSet.new([{MyModule, :action, 3}])

      result =
        start()
        |> add_edge({MyModule, :action, 3}, {MyModule, :helper, 1})
        |> add_edge({MyModule, :helper, 1}, {Hologram.DB, :sql, 3})
        |> add_edge({Hologram.DB, :sql, 3}, callback_call_vertex())
        |> add_edge({MyModule, :action, 3}, {MyModule, :neighbour, 1})
        |> add_edge({MyModule, :neighbour, 1}, callback_call_vertex())
        |> list_async_copy_mfas(async_mfas)

      assert {Hologram.DB, :sql, 3} in server_only_mfas()
      assert result == MapSet.new([{MyModule, :neighbour, 1}])
    end

    test "doesn't list what only a server-only function calls" do
      async_mfas = MapSet.new([{MyModule, :action, 3}])

      result =
        start()
        |> add_edge({MyModule, :action, 3}, {Hologram.DB, :sql, 3})
        |> add_edge({Hologram.DB, :sql, 3}, {MyModule, :helper, 1})
        |> add_edge({MyModule, :helper, 1}, callback_call_vertex())
        |> add_edge({MyModule, :action, 3}, {MyModule, :neighbour, 1})
        |> add_edge({MyModule, :neighbour, 1}, callback_call_vertex())
        |> list_async_copy_mfas(async_mfas)

      assert {Hologram.DB, :sql, 3} in server_only_mfas()
      assert result == MapSet.new([{MyModule, :neighbour, 1}])
    end

    test "doesn't list dynamic call vertices" do
      async_mfas = MapSet.new([{MyModule, :action, 3}])
      dynamic_call = {:dynamic_call, {MyModule, :action, 3}, :fun, 1, :open}

      result =
        start()
        |> add_edge({MyModule, :action, 3}, dynamic_call)
        |> add_edge(dynamic_call, callback_call_vertex())
        |> add_edge({MyModule, :action, 3}, {MyModule, :neighbour, 1})
        |> add_edge({MyModule, :neighbour, 1}, callback_call_vertex())
        |> list_async_copy_mfas(async_mfas)

      assert result == MapSet.new([{MyModule, :neighbour, 1}])
    end

    test "doesn't list module vertices or follow their edges" do
      async_mfas = MapSet.new([{MyModule, :action, 3}])

      result =
        start()
        |> add_edge({MyModule, :action, 3}, OtherModule)
        |> add_edge(OtherModule, {OtherModule, :fun, 1})
        |> add_edge({OtherModule, :fun, 1}, callback_call_vertex())
        |> add_edge({MyModule, :action, 3}, {MyModule, :neighbour, 1})
        |> add_edge({MyModule, :neighbour, 1}, callback_call_vertex())
        |> list_async_copy_mfas(async_mfas)

      assert result == MapSet.new([{MyModule, :neighbour, 1}])
    end

    test "lists the implementations of a reached protocol" do
      async_mfas = MapSet.new([{MyModule, :action, 3}])

      result =
        start()
        |> add_edge({MyModule, :action, 3}, {MyProtocol, :fun, 1})
        |> add_edge({MyProtocol, :fun, 1}, {MyProtocol.Atom, :__impl__, 1})
        |> add_edge({MyProtocol, :fun, 1}, {MyProtocol.Atom, :fun, 1})
        |> add_edge({MyProtocol.Atom, :fun, 1}, callback_call_vertex())
        |> list_async_copy_mfas(async_mfas)

      assert result == MapSet.new([{MyProtocol, :fun, 1}, {MyProtocol.Atom, :fun, 1}])
    end

    test "lists the callers of a protocol whose implementation calls a callback" do
      async_mfas = MapSet.new([{MyModule, :action, 3}])

      result =
        start()
        |> add_edge({MyModule, :action, 3}, {MyModule, :helper, 1})
        |> add_edge({MyModule, :helper, 1}, {MyProtocol, :fun, 1})
        |> add_edge({MyProtocol, :fun, 1}, {MyProtocol.Atom, :fun, 1})
        |> add_edge({MyProtocol, :fun, 1}, {MyProtocol.Integer, :fun, 1})
        |> add_edge({MyProtocol.Atom, :fun, 1}, {:lists, :foldr, 3})
        |> add_non_discoverable_edges()
        |> list_async_copy_mfas(async_mfas)

      assert result ==
               MapSet.new([
                 {MyModule, :helper, 1},
                 {MyProtocol, :fun, 1},
                 {MyProtocol.Atom, :fun, 1}
               ])
    end

    test "doesn't list the functions of an exception module or anything reaching a callback call only through them" do
      module_info_plt = PLT.start()
      PLT.put(module_info_plt, MyError, %{exception?: true, struct?: true})

      async_mfas = MapSet.new([{MyModule, :action, 3}])

      result =
        [module_info_plt: module_info_plt]
        |> start()
        |> add_edge({MyModule, :action, 3}, {MyModule, :raise_error, 1})
        |> add_edge({MyModule, :raise_error, 1}, {MyError, :exception, 1})
        |> add_edge({MyError, :exception, 1}, {MyError, :message, 1})
        |> add_edge({MyError, :message, 1}, callback_call_vertex())
        |> list_async_copy_mfas(async_mfas)

      assert result == MapSet.new()
    end

    test "doesn't list Exception functions or anything reaching a callback call only through them" do
      async_mfas = MapSet.new([{MyModule, :action, 3}])

      result =
        start()
        |> add_edge({MyModule, :action, 3}, {MyModule, :format, 1})
        |> add_edge({MyModule, :format, 1}, {Exception, :format_banner, 3})
        |> add_edge({Exception, :format_banner, 3}, {Exception, :format_exit, 1})
        |> add_edge({Exception, :format_exit, 1}, callback_call_vertex())
        |> list_async_copy_mfas(async_mfas)

      assert result == MapSet.new()
    end

    test "doesn't list struct building functions or anything reaching a callback call only through them" do
      async_mfas = MapSet.new([{MyModule, :action, 3}])

      result =
        start()
        |> add_edge({MyModule, :action, 3}, {MyModule, :new, 1})
        |> add_edge({MyModule, :new, 1}, {MyStruct, :__struct__, 1})
        |> add_edge({MyStruct, :__struct__, 1}, callback_call_vertex())
        |> add_edge({MyModule, :action, 3}, {MyModule, :new_checked, 1})
        |> add_edge({MyModule, :new_checked, 1}, {Kernel, :struct!, 2})
        |> add_edge({Kernel, :struct!, 2}, callback_call_vertex())
        |> add_edge({MyModule, :action, 3}, {MyModule, :new_plain, 1})
        |> add_edge({MyModule, :new_plain, 1}, {Kernel, :struct, 2})
        |> add_edge({Kernel, :struct, 2}, callback_call_vertex())
        |> add_edge({MyModule, :action, 3}, {MyModule, :default, 0})
        |> add_edge({MyModule, :default, 0}, {MyStruct, :__struct__, 0})
        |> add_edge({MyStruct, :__struct__, 0}, callback_call_vertex())
        |> list_async_copy_mfas(async_mfas)

      assert result == MapSet.new()
    end

    test "lists a function that reaches a callback call through error building code and another path" do
      async_mfas = MapSet.new([{MyModule, :action, 3}])

      result =
        start()
        |> add_edge({MyModule, :action, 3}, {MyModule, :helper, 1})
        |> add_edge({MyModule, :helper, 1}, {Kernel, :struct!, 2})
        |> add_edge({Kernel, :struct!, 2}, callback_call_vertex())
        |> add_edge({MyModule, :helper, 1}, {MyModule, :mapper, 2})
        |> add_edge({MyModule, :mapper, 2}, callback_call_vertex())
        |> list_async_copy_mfas(async_mfas)

      assert result == MapSet.new([{MyModule, :helper, 1}, {MyModule, :mapper, 2}])
    end

    test "does not copy the graph out of the agent" do
      call_graph =
        start()
        |> add_edge({MyModule, :action, 3}, {MyModule, :helper, 1})
        |> add_edge({MyModule, :helper, 1}, callback_call_vertex())

      async_mfas = MapSet.new([{MyModule, :action, 3}])

      result = call_without_copying_graph(fn -> list_async_copy_mfas(call_graph, async_mfas) end)

      assert result == MapSet.new([{MyModule, :helper, 1}])
    end

    test "doesn't list OTP vertices, what leads to a callback call only through one, or what only one leads to" do
      async_mfas = MapSet.new([{MyModule, :action, 3}])
      otp_vertex = otp_vertex(OtherModule)

      # The edge right to the OTP vertex is there for the walks to meet it without the module vertex,
      # which stops them too.
      result =
        start()
        |> add_edge({MyModule, :action, 3}, {MyModule, :start, 0})
        |> add_edge({MyModule, :start, 0}, OtherModule)
        |> add_edge({MyModule, :start, 0}, otp_vertex)
        |> add_edge(OtherModule, otp_vertex)
        |> add_edge(otp_vertex, {OtherModule, :init, 1})
        |> add_edge({OtherModule, :init, 1}, callback_call_vertex())
        |> list_async_copy_mfas(async_mfas)

      assert result == MapSet.new()
    end
  end

  describe "list_async_mfas/1" do
    test "returns empty set when Task.await/1 is not in the graph" do
      result =
        start()
        |> add_edge({MyModule, :action, 3}, {MyModule, :helper, 1})
        |> list_async_mfas()

      assert result == MapSet.new()
    end

    test "returns MFAs that directly call Task.await/1" do
      result =
        start()
        |> add_edge({MyModule, :action, 3}, {Task, :await, 1})
        |> list_async_mfas()

      assert result == MapSet.new([{MyModule, :action, 3}, {Task, :await, 1}])
    end

    test "returns MFAs that transitively call Task.await/1" do
      result =
        start()
        |> add_edge({MyModule, :action, 3}, {MyModule, :fetch_data, 1})
        |> add_edge({MyModule, :fetch_data, 1}, {Task, :await, 1})
        |> list_async_mfas()

      assert result ==
               MapSet.new([
                 {MyModule, :action, 3},
                 {MyModule, :fetch_data, 1},
                 {Task, :await, 1}
               ])
    end

    test "excludes MFAs that do not reach Task.await/1" do
      result =
        start()
        |> add_edge({MyModule, :action, 3}, {Task, :await, 1})
        |> add_edge({OtherModule, :action, 3}, {OtherModule, :sync_helper, 1})
        |> list_async_mfas()

      assert result == MapSet.new([{MyModule, :action, 3}, {Task, :await, 1}])
    end

    test "excludes module vertices (non-MFA)" do
      result =
        start()
        |> add_edge(MyModule, {MyModule, :action, 3})
        |> add_edge({MyModule, :action, 3}, {Task, :await, 1})
        |> list_async_mfas()

      assert result == MapSet.new([{MyModule, :action, 3}, {Task, :await, 1}])
    end

    test "does not mark MFAs as async when they only reach Task.await/1 through a module vertex" do
      result =
        start()
        |> add_edge({MyModule, :my_fun, 1}, OtherModule)
        |> add_edge(OtherModule, {OtherModule, :fetch_data, 1})
        |> add_edge({OtherModule, :fetch_data, 1}, {Task, :await, 1})
        |> list_async_mfas()

      assert result == MapSet.new([{OtherModule, :fetch_data, 1}, {Task, :await, 1}])
    end

    test "excludes Erlang functions and what reaches Task.await/1 only through one without an Erlang info PLT" do
      result =
        start()
        |> add_edge({:my_module, :direct, 0}, {Task, :await, 1})
        |> add_edge({:my_module, :indirect, 0}, {MyModule, :fetch_data, 1})
        |> add_edge({MyModule, :fetch_data, 1}, {Task, :await, 1})
        |> add_edge({OtherModule, :action, 3}, {:my_module, :indirect, 0})
        |> list_async_mfas()

      assert result == MapSet.new([{MyModule, :fetch_data, 1}, {Task, :await, 1}])
    end

    test "includes compiled Erlang functions and what reaches Task.await/1 through one" do
      erlang_info_plt =
        PLT.put(PLT.start(), :my_module, erlang_info(%{{:direct, 0} => [], {:indirect, 0} => []}))

      result =
        [erlang_info_plt: erlang_info_plt]
        |> start()
        |> add_edge({:my_module, :direct, 0}, {Task, :await, 1})
        |> add_edge({:my_module, :indirect, 0}, {MyModule, :fetch_data, 1})
        |> add_edge({MyModule, :fetch_data, 1}, {Task, :await, 1})
        |> add_edge({OtherModule, :action, 3}, {:my_module, :indirect, 0})
        |> list_async_mfas()

      assert result ==
               MapSet.new([
                 {:my_module, :direct, 0},
                 {:my_module, :indirect, 0},
                 {MyModule, :fetch_data, 1},
                 {OtherModule, :action, 3},
                 {Task, :await, 1}
               ])
    end

    test "excludes compiled :erlang functions and what reaches Task.await/1 only through one" do
      erlang_info_plt =
        PLT.put(PLT.start(), :erlang, erlang_info(%{{:direct, 0} => [], {:indirect, 0} => []}))

      result =
        [erlang_info_plt: erlang_info_plt]
        |> start()
        |> add_edge({:erlang, :direct, 0}, {Task, :await, 1})
        |> add_edge({:erlang, :indirect, 0}, {MyModule, :fetch_data, 1})
        |> add_edge({MyModule, :fetch_data, 1}, {Task, :await, 1})
        |> add_edge({OtherModule, :action, 3}, {:erlang, :indirect, 0})
        |> list_async_mfas()

      assert result == MapSet.new([{MyModule, :fetch_data, 1}, {Task, :await, 1}])
    end

    test "goes through gated calls and leaves them out" do
      from = {MyModule, :from, 0}
      to = {MyModule, :to, 0}
      gated_call = gated_call_vertex(:pretty_print, from, to)

      result =
        start()
        |> add_edge(from, gated_call)
        |> add_edge(gated_call, to)
        |> add_edge(to, {Task, :await, 1})
        |> list_async_mfas()

      assert result == MapSet.new([from, to, {Task, :await, 1}])
    end

    test "excludes hand-ported Erlang functions and what reaches Task.await/1 only through one" do
      erlang_info_plt =
        PLT.put(PLT.start(), :my_module, erlang_info(%{{:compiled, 0} => []}))

      result =
        [erlang_info_plt: erlang_info_plt]
        |> start()
        |> add_edge({:my_module, :hand_ported, 0}, {MyModule, :fetch_data, 1})
        |> add_edge({MyModule, :fetch_data, 1}, {Task, :await, 1})
        |> add_edge({OtherModule, :action, 3}, {:my_module, :hand_ported, 0})
        |> list_async_mfas()

      assert result == MapSet.new([{MyModule, :fetch_data, 1}, {Task, :await, 1}])
    end

    test "excludes manually ported functions and what reaches Task.await/1 only through one" do
      result =
        start()
        |> add_edge({IO, :inspect, 3}, {MyModule, :fetch_data, 1})
        |> add_edge({MyModule, :fetch_data, 1}, {Task, :await, 1})
        |> add_edge({OtherModule, :action, 3}, {IO, :inspect, 3})
        |> list_async_mfas()

      assert {IO, :inspect, 3} in manually_ported_elixir_mfas()
      assert result == MapSet.new([{MyModule, :fetch_data, 1}, {Task, :await, 1}])
    end

    test "excludes server-only functions and what reaches Task.await/1 only through one" do
      result =
        start()
        |> add_edge({Hologram.DB, :sql, 3}, {MyModule, :fetch_data, 1})
        |> add_edge({MyModule, :fetch_data, 1}, {Task, :await, 1})
        |> add_edge({OtherModule, :action, 3}, {Hologram.DB, :sql, 3})
        |> list_async_mfas()

      assert {Hologram.DB, :sql, 3} in server_only_mfas()
      assert result == MapSet.new([{MyModule, :fetch_data, 1}, {Task, :await, 1}])
    end

    test "does not copy the graph out of the agent" do
      call_graph = add_edge(start(), {MyModule, :action, 3}, {Task, :await, 1})

      async_mfas = call_without_copying_graph(fn -> list_async_mfas(call_graph) end)

      assert async_mfas == MapSet.new([{MyModule, :action, 3}, {Task, :await, 1}])
    end

    test "does not mark MFAs as async when they only name a module whose OTP callback awaits" do
      result =
        otp_call_graph_fixture()
        |> add_edge({MyModule, :start, 0}, Module61)
        |> add_edge({OtherModule, :start, 0}, otp_vertex(Module61))
        |> list_async_mfas()

      assert result == MapSet.new([{Module61, :handle_call, 3}, {Task, :await, 1}])
    end

    test "does not mark a supervisor as async when a callback of its child awaits" do
      call_graph = otp_call_graph_fixture()
      build(call_graph, IR.for_module(Module62))

      assert has_edge?(call_graph, {Module62, :init, 1}, otp_vertex(Module61))

      assert list_async_mfas(call_graph) ==
               MapSet.new([{Module61, :handle_call, 3}, {Task, :await, 1}])
    end
  end

  describe "list_callers/2" do
    test "lists the vertices with an edge to one of the given ones", %{
      empty_call_graph: call_graph
    } do
      add_edges(call_graph, [{:a, :target_1}, {:b, :target_2}, {:c, :other}])

      assert list_callers(call_graph, [:target_1, :target_2]) == MapSet.new([:a, :b])
    end

    test "lists the function that makes a gated call", %{empty_call_graph: call_graph} do
      from = {MyModule, :from, 0}
      to = {MyModule, :to, 0}
      gated_call = gated_call_vertex(:pretty_print, from, to)
      add_edges(call_graph, [{from, gated_call}, {gated_call, to}])

      assert list_callers(call_graph, [to]) == MapSet.new([from])
    end
  end

  describe "list_chunk_entries/2" do
    test "leaves out an implementation for a built-in type" do
      result = list_chunk_entries([Protocol1], module_info_plt_fixture())

      refute Map.has_key?(result, Integer)
    end

    test "leaves out an implementation of a protocol not given" do
      result = list_chunk_entries([Protocol1], module_info_plt_fixture())

      assert result[Module12] == [{Module12, :__struct__, 0}, {Module12, :__struct__, 1}]
    end

    test "leaves out the struct types of the Hex build tool" do
      module_info_plt = PLT.clone(module_info_plt_fixture())
      PLT.put(module_info_plt, Hex.NoSuchStruct, %{struct?: true})

      result = list_chunk_entries([], module_info_plt)

      refute Map.has_key?(result, Hex.NoSuchStruct)
    end

    test "leaves out the exceptions of the Hex build tool" do
      module_info_plt = PLT.clone(module_info_plt_fixture())
      PLT.put(module_info_plt, Hex.NoSuchError, %{exception?: true, struct?: true})

      result = list_chunk_entries([], module_info_plt)

      refute Map.has_key?(result, Hex.NoSuchError)
    end

    test "leaves out the implementations of the Hex build tool" do
      module_info_plt = PLT.clone(module_info_plt_fixture())

      PLT.put(module_info_plt, String.Chars.Hex.NoSuchStruct, %{
        protocol_implementation?: true,
        implementation_for: Hex.NoSuchStruct,
        implemented_protocol: String.Chars
      })

      result = list_chunk_entries([String.Chars], module_info_plt)

      refute Map.has_key?(result, Hex.NoSuchStruct)
    end

    test "lists the message function of an exception type" do
      exception = Hologram.Test.Fixtures.Compiler.CallGraph.NoSuchError

      module_info_plt = PLT.clone(module_info_plt_fixture())
      PLT.put(module_info_plt, exception, %{exception?: true, struct?: true})

      result = list_chunk_entries([], module_info_plt)

      assert result[exception] == [
               {exception, :__struct__, 0},
               {exception, :__struct__, 1},
               {exception, :message, 1}
             ]
    end

    test "lists the implementation of a struct type" do
      struct_1_impl = Module.safe_concat(Protocol1, Struct1)

      result = list_chunk_entries([Protocol1], module_info_plt_fixture())

      assert result[Struct1] == [
               {struct_1_impl, :__impl__, 1},
               {struct_1_impl, :my_fun, 1},
               {Struct1, :__struct__, 0},
               {Struct1, :__struct__, 1}
             ]
    end

    test "lists the implementations of every given protocol under their type" do
      struct_1_impl = Module.safe_concat(Protocol1, Struct1)
      string_chars_impl = Hologram.Test.Fixtures.Compiler.CallGraph.NoSuchImpl

      module_info_plt = PLT.clone(module_info_plt_fixture())

      PLT.put(module_info_plt, string_chars_impl, %{
        protocol_implementation?: true,
        implementation_for: Struct1,
        implemented_protocol: String.Chars
      })

      result = list_chunk_entries([Protocol1, String.Chars], module_info_plt)

      assert result[Struct1] == [
               {string_chars_impl, :__impl__, 1},
               {string_chars_impl, :to_string, 1},
               {struct_1_impl, :__impl__, 1},
               {struct_1_impl, :my_fun, 1},
               {Struct1, :__struct__, 0},
               {Struct1, :__struct__, 1}
             ]

      assert result[Module12] == [
               {Module12, :__struct__, 0},
               {Module12, :__struct__, 1},
               {StringCharsModule12, :__impl__, 1},
               {StringCharsModule12, :to_string, 1}
             ]
    end

    test "lists the struct functions of a struct type with no implementation" do
      result = list_chunk_entries([Protocol1], module_info_plt_fixture())

      assert result[Module25] == [{Module25, :__struct__, 0}, {Module25, :__struct__, 1}]
    end

    test "lists the struct and message functions of every struct type for no protocols" do
      module_info_plt = module_info_plt_fixture()

      result = list_chunk_entries([], module_info_plt)

      assert result[Struct1] == [{Struct1, :__struct__, 0}, {Struct1, :__struct__, 1}]

      vertices =
        result
        |> Map.values()
        |> Enum.concat()

      assert Enum.all?(vertices, fn
               {_module, :__struct__, _arity} ->
                 true

               {module, :message, 1} ->
                 PLT.get!(module_info_plt, module).exception?

               _vertex ->
                 false
             end)
    end

    test "lists no entry for a module that is no struct" do
      result = list_chunk_entries([Protocol1], module_info_plt_fixture())

      refute Map.has_key?(result, Module43)
    end
  end

  describe "list_chunk_mfas_by_type/5" do
    setup do
      modules = reach_modules()
      call_graph = reach_full(modules)
      entries_by_type = list_chunk_entries([ReachTest.Proto], call_graph.module_info_plt)

      [
        call_graph: call_graph,
        client_protocols: MapSet.new([ReachTest.Proto]),
        entries_by_type: entries_by_type
      ]
    end

    # A value of any type can reach a call of a protocol that only chunk code calls, and nothing
    # but that code can dispatch it, so the calling type's chunks carry all of its implementations.
    test "includes every implementation of a protocol only the type's code calls", %{
      client_protocols: client_protocols
    } do
      call_graph = reach_full(reach_modules_with_chunk_only_protocol())
      entries_by_type = list_chunk_entries([ReachTest.Proto], call_graph.module_info_plt)

      result = list_chunk_mfas_by_type(call_graph, entries_by_type, client_protocols, [])

      assert result[ReachTest.TypeB] == [
               {ReachTest.ImplHelper, :fun, 0},
               {ReachTest.Proto.TypeB, :__impl__, 1},
               {ReachTest.Proto.TypeB, :fun, 1},
               {ReachTest.Proto2, :fun, 1},
               {ReachTest.Proto2.TypeC, :__impl__, 1},
               {ReachTest.Proto2.TypeC, :fun, 1},
               {ReachTest.TypeB, :__struct__, 0},
               {ReachTest.TypeB, :__struct__, 1}
             ]

      # The implementation is for a protocol the client cannot call, so TypeC's own chunks hold its
      # struct functions alone.
      assert result[ReachTest.TypeC] == [
               {ReachTest.TypeC, :__struct__, 0},
               {ReachTest.TypeC, :__struct__, 1}
             ]
    end

    test "includes the gated code of the types whose own code can need it", %{
      client_protocols: client_protocols
    } do
      modules =
        []
        |> reach_modules_with_format()
        |> Map.merge(%{
          ReachTest.Proto.TypeA => reach_impl(ReachTest.TypeA, [@light_format]),
          ReachTest.Proto.TypeB => reach_impl(ReachTest.TypeB, [@heavy_format])
        })

      call_graph = reach_full(modules)
      entries_by_type = list_chunk_entries([ReachTest.Proto], call_graph.module_info_plt)

      result = list_chunk_mfas_by_type(call_graph, entries_by_type, client_protocols, [])

      assert {:io_lib_format, :print, 12} in result[ReachTest.TypeA]
      refute {:io_lib_pretty, :print, 2} in result[ReachTest.TypeA]

      assert {:io_lib_format, :print, 12} in result[ReachTest.TypeB]
      assert {:io_lib_pretty, :print, 2} in result[ReachTest.TypeB]
    end

    test "includes the gated code of a type that can need it when the runtime has the caller only",
         %{
           client_protocols: client_protocols
         } do
      modules =
        []
        |> reach_modules_with_format()
        |> Map.put(
          ReachTest.Proto.TypeB,
          reach_impl(ReachTest.TypeB, [@heavy_format])
        )

      call_graph = reach_full(modules)
      entries_by_type = list_chunk_entries([ReachTest.Proto], call_graph.module_info_plt)

      result =
        list_chunk_mfas_by_type(call_graph, entries_by_type, client_protocols, @format_mfas)

      refute {:io_lib_format, :print, 12} in result[ReachTest.TypeB]
      assert {:io_lib_pretty, :print, 2} in result[ReachTest.TypeB]
    end

    test "includes the gated code of a rule that is off", %{client_protocols: client_protocols} do
      modules =
        []
        |> reach_modules_with_format()
        |> Map.put(
          ReachTest.Proto.TypeB,
          reach_impl(ReachTest.TypeB, [@light_format])
        )

      call_graph = reach_full(modules)
      entries_by_type = list_chunk_entries([ReachTest.Proto], call_graph.module_info_plt)
      graph = get_graph(call_graph)

      list_mfas = fn off_rules ->
        call_graph
        |> list_chunk_mfas_by_type(entries_by_type, client_protocols, [], MapSet.new(off_rules))
        |> Map.fetch!(ReachTest.TypeB)
      end

      refute @pretty_print in list_mfas.([])
      refute @pretty_print in list_mfas.([:unknown_feature])
      assert @pretty_print in list_mfas.([:pretty_print])

      assert get_graph(call_graph) == graph
    end

    # The type's code has no edge to the runtime's function it can call.
    test "includes the gated code the runtime lacks for a type that calls a guarded function by its name",
         %{client_protocols: client_protocols} do
      modules =
        []
        |> reach_modules_with_format()
        |> Map.merge(%{
          ReachTest.Proto.TypeA => reach_impl(ReachTest.TypeA, [@light_format]),
          ReachTest.Proto.TypeB => reach_impl(ReachTest.TypeB, [@format_by_name])
        })

      call_graph = reach_full(modules)
      entries_by_type = list_chunk_entries([ReachTest.Proto], call_graph.module_info_plt)

      list_mfas = fn runtime_mfas ->
        list_chunk_mfas_by_type(call_graph, entries_by_type, client_protocols, runtime_mfas)
      end

      result = list_mfas.(@format_mfas)
      refute @pretty_print in result[ReachTest.TypeA]
      assert @pretty_print in result[ReachTest.TypeB]

      refute @pretty_print in list_mfas.([@pretty_print | @format_mfas])[ReachTest.TypeB]
    end

    test "includes what an exception type's message function calls", %{
      client_protocols: client_protocols
    } do
      call_graph = reach_full(reach_modules_with_exception())
      entries_by_type = list_chunk_entries([ReachTest.Proto], call_graph.module_info_plt)

      result = list_chunk_mfas_by_type(call_graph, entries_by_type, client_protocols, [])

      assert result[ReachTest.Error] == [
               {ReachTest.Error, :__struct__, 0},
               {ReachTest.Error, :__struct__, 1},
               {ReachTest.Error, :message, 1},
               {ReachTest.MessageHelper, :fun, 0}
             ]
    end

    test "includes the implementation for a struct type the type's code names", %{
      client_protocols: client_protocols
    } do
      modules =
        Map.put(
          reach_modules(),
          ReachTest.Proto.TypeB,
          {%{
             protocol_implementation?: true,
             implementation_for: ReachTest.TypeB,
             implemented_protocol: ReachTest.Proto
           },
           [
             {:__impl__, 1, []},
             {:fun, 1, [{ReachTest.Proto, :fun, 1}, {ReachTest.TypeA, :__struct__, 0}]}
           ]}
        )

      call_graph = reach_full(modules)
      entries_by_type = list_chunk_entries([ReachTest.Proto], call_graph.module_info_plt)

      result = list_chunk_mfas_by_type(call_graph, entries_by_type, client_protocols, [])

      assert result[ReachTest.TypeB] == [
               {ReachTest.ImplHelper, :fun, 0},
               {ReachTest.Proto, :fun, 1},
               {ReachTest.Proto.TypeA, :__impl__, 1},
               {ReachTest.Proto.TypeA, :fun, 1},
               {ReachTest.Proto.TypeB, :__impl__, 1},
               {ReachTest.Proto.TypeB, :fun, 1},
               {ReachTest.TypeA, :__struct__, 0},
               {ReachTest.TypeB, :__struct__, 0},
               {ReachTest.TypeB, :__struct__, 1}
             ]
    end

    # A struct's default map can hold a struct of another type, and the client builds both from the
    # module: the other type's code comes with the type.
    test "includes what another struct type's module vertex leads to", %{
      client_protocols: client_protocols
    } do
      call_graph = reach_full(reach_modules())
      add_edge(call_graph, {ReachTest.TypeA, :__struct__, 0}, ReachTest.TypeB)
      # The type's own implementation dispatches the protocol, so the other type's enters.
      add_edge(call_graph, {ReachTest.Proto.TypeA, :fun, 1}, {ReachTest.Proto, :fun, 1})
      entries_by_type = list_chunk_entries([ReachTest.Proto], call_graph.module_info_plt)

      result = list_chunk_mfas_by_type(call_graph, entries_by_type, client_protocols, [])

      assert {ReachTest.TypeB, :__struct__, 0} in result[ReachTest.TypeA]
      assert {ReachTest.TypeB, :__struct__, 1} in result[ReachTest.TypeA]
      assert {ReachTest.Proto.TypeB, :fun, 1} in result[ReachTest.TypeA]
    end

    # A client protocol's implementations arrive with the values of their types, so a call of one
    # brings none along for a type the calling code does not name.
    test "leaves out the implementation of a client protocol for a struct type the type's code does not name",
         %{client_protocols: client_protocols} do
      modules =
        Map.put(
          reach_modules(),
          ReachTest.Proto.TypeB,
          {%{
             protocol_implementation?: true,
             implementation_for: ReachTest.TypeB,
             implemented_protocol: ReachTest.Proto
           }, [{:__impl__, 1, []}, {:fun, 1, [{ReachTest.Proto, :fun, 1}]}]}
        )

      call_graph = reach_full(modules)
      entries_by_type = list_chunk_entries([ReachTest.Proto], call_graph.module_info_plt)

      result = list_chunk_mfas_by_type(call_graph, entries_by_type, client_protocols, [])

      assert result[ReachTest.TypeB] == [
               {ReachTest.Proto, :fun, 1},
               {ReachTest.Proto.TypeB, :__impl__, 1},
               {ReachTest.Proto.TypeB, :fun, 1},
               {ReachTest.TypeB, :__struct__, 0},
               {ReachTest.TypeB, :__struct__, 1}
             ]
    end

    test "leaves out a type whose every MFA the runtime holds", %{
      call_graph: call_graph,
      client_protocols: client_protocols,
      entries_by_type: entries_by_type
    } do
      runtime_mfas = [
        {ReachTest.ImplHelper, :fun, 0},
        {ReachTest.Proto.TypeA, :__impl__, 1},
        {ReachTest.Proto.TypeA, :fun, 1},
        {ReachTest.TypeA, :__struct__, 0},
        {ReachTest.TypeA, :__struct__, 1}
      ]

      result =
        list_chunk_mfas_by_type(call_graph, entries_by_type, client_protocols, runtime_mfas)

      assert Map.keys(result) == [ReachTest.TypeB]
    end

    test "leaves out the MFAs the runtime holds", %{
      call_graph: call_graph,
      client_protocols: client_protocols,
      entries_by_type: entries_by_type
    } do
      runtime_mfas = [{ReachTest.ImplHelper, :fun, 0}, {ReachTest.Unreached, :fun, 0}]

      result =
        list_chunk_mfas_by_type(call_graph, entries_by_type, client_protocols, runtime_mfas)

      assert result == %{
               ReachTest.TypeA => [
                 {ReachTest.Proto.TypeA, :__impl__, 1},
                 {ReachTest.Proto.TypeA, :fun, 1},
                 {ReachTest.TypeA, :__struct__, 0},
                 {ReachTest.TypeA, :__struct__, 1}
               ],
               ReachTest.TypeB => [
                 {ReachTest.Proto.TypeB, :__impl__, 1},
                 {ReachTest.Proto.TypeB, :fun, 1},
                 {ReachTest.TypeB, :__struct__, 0},
                 {ReachTest.TypeB, :__struct__, 1}
               ]
             }
    end

    test "leaves out the struct functions the runtime holds", %{
      call_graph: call_graph,
      client_protocols: client_protocols,
      entries_by_type: entries_by_type
    } do
      runtime_mfas = [{ReachTest.TypeA, :__struct__, 0}, {ReachTest.TypeA, :__struct__, 1}]

      result =
        list_chunk_mfas_by_type(call_graph, entries_by_type, client_protocols, runtime_mfas)

      assert result[ReachTest.TypeA] == [
               {ReachTest.ImplHelper, :fun, 0},
               {ReachTest.Proto.TypeA, :__impl__, 1},
               {ReachTest.Proto.TypeA, :fun, 1}
             ]
    end

    # A struct's default map names the struct's own module, and a module's vertex leads to what a
    # named module can be asked dynamically. The type's entries are that already.
    test "leaves out what the type's own module vertex leads to", %{
      client_protocols: client_protocols
    } do
      call_graph = reach_full(reach_modules())
      add_edge(call_graph, {ReachTest.TypeA, :__struct__, 0}, ReachTest.TypeA)
      add_edge(call_graph, ReachTest.TypeA, {ReachTest.Unreached, :fun, 0})
      entries_by_type = list_chunk_entries([ReachTest.Proto], call_graph.module_info_plt)

      result = list_chunk_mfas_by_type(call_graph, entries_by_type, client_protocols, [])

      refute {ReachTest.Unreached, :fun, 0} in result[ReachTest.TypeA]
      assert {ReachTest.TypeA, :__struct__, 0} in result[ReachTest.TypeA]
    end

    test "leaves out a server-only function and what it calls", %{full_call_graph: call_graph} do
      sql_call_graph =
        call_graph
        |> CallGraph.clone()
        |> add_edge({StringCharsModule12, :to_string, 1}, {Hologram.DB, :sql, 1})

      entries_by_type = %{Module12 => [{StringCharsModule12, :to_string, 1}]}
      client_protocols = MapSet.new([String.Chars])

      mfas =
        list_chunk_mfas_by_type(sql_call_graph, entries_by_type, client_protocols, [])[Module12]

      assert {StringCharsModule12, :to_string, 1} in mfas

      refute {Hologram.DB, :sql, 1} in mfas
      refute {Hologram.DB, :sql, 3} in mfas
      assert driver_mfas(mfas) == []
    end

    test "lists the struct functions of a type with no implementation of a client protocol", %{
      client_protocols: client_protocols
    } do
      modules =
        Map.put(
          reach_modules(),
          ReachTest.TypeC,
          {%{struct?: true}, [{:__struct__, 0, []}, {:__struct__, 1, []}]}
        )

      call_graph = reach_full(modules)
      entries_by_type = list_chunk_entries([ReachTest.Proto], call_graph.module_info_plt)

      result = list_chunk_mfas_by_type(call_graph, entries_by_type, client_protocols, [])

      assert result[ReachTest.TypeC] == [
               {ReachTest.TypeC, :__struct__, 0},
               {ReachTest.TypeC, :__struct__, 1}
             ]
    end

    # A page lists no reflection function of a schema only an implementation's code names, since the
    # schema's module vertex brings them into the chunk (see list_page_mfas/5).
    test "lists the reflection functions of an Ecto schema the type's code names", %{
      client_protocols: client_protocols
    } do
      call_graph = reach_full(reach_modules_with_schema())
      add_edge(call_graph, {ReachTest.Proto.TypeA, :fun, 1}, ReachTest.Schema)
      entries_by_type = list_chunk_entries([ReachTest.Proto], call_graph.module_info_plt)

      result = list_chunk_mfas_by_type(call_graph, entries_by_type, client_protocols, [])

      assert {ReachTest.Schema, :__changeset__, 0} in result[ReachTest.TypeA]
      assert {ReachTest.Schema, :__schema__, 1} in result[ReachTest.TypeA]
      assert {ReachTest.Schema, :__schema__, 2} in result[ReachTest.TypeA]
    end

    # The schema's implementation passes the schema's own name to a helper. The walk stops at the
    # schema's own module vertex, so nothing but the helper's dynamic call brings the function.
    test "lists the reflection function of an Ecto schema its own code calls on a module it does not name",
         %{client_protocols: client_protocols} do
      edges = [
        {{ReachTest.Proto.Schema, :fun, 1}, ReachTest.Schema},
        reach_reflection_edge({ReachTest.ImplHelper, :fun, 0}, {:param, 0})
      ]

      result = reach_schema_chunk_mfas(edges, client_protocols, [])

      assert result[ReachTest.Schema] == [
               {ReachTest.ImplHelper, :fun, 0},
               {ReachTest.Proto.Schema, :__impl__, 1},
               {ReachTest.Proto.Schema, :fun, 1},
               {ReachTest.Schema, :__changeset__, 0},
               {ReachTest.Schema, :__struct__, 0},
               {ReachTest.Schema, :__struct__, 1}
             ]
    end

    test "lists a reflection function an Ecto schema's code calls both by name and on a module it does not name once",
         %{client_protocols: client_protocols} do
      edges = [
        {{ReachTest.Proto.Schema, :fun, 1}, {ReachTest.Schema, :__changeset__, 0}},
        reach_reflection_edge({ReachTest.ImplHelper, :fun, 0}),
        reach_reflection_edge({ReachTest.Proto.Schema, :fun, 1})
      ]

      result = reach_schema_chunk_mfas(edges, client_protocols, [])

      assert Enum.count(result[ReachTest.Schema], &(&1 == {ReachTest.Schema, :__changeset__, 0})) ==
               1
    end

    test "leaves out an Ecto schema's own reflection function the runtime holds", %{
      client_protocols: client_protocols
    } do
      edges = [reach_reflection_edge({ReachTest.ImplHelper, :fun, 0})]
      runtime_mfas = [{ReachTest.Schema, :__changeset__, 0}]

      result = reach_schema_chunk_mfas(edges, client_protocols, runtime_mfas)

      assert {ReachTest.Proto.Schema, :fun, 1} in result[ReachTest.Schema]
      refute {ReachTest.Schema, :__changeset__, 0} in result[ReachTest.Schema]
    end

    # ReachTest.Proto.TypeB makes the call, and ReachTest.Proto.Schema makes none.
    test "leaves out the reflection functions of an Ecto schema whose own code makes no such call",
         %{client_protocols: client_protocols} do
      edges = [
        {{ReachTest.Proto.Schema, :fun, 1}, ReachTest.Schema},
        reach_reflection_edge({ReachTest.Proto.TypeB, :fun, 1})
      ]

      result = reach_schema_chunk_mfas(edges, client_protocols, [])

      assert result[ReachTest.Schema] == [
               {ReachTest.ImplHelper, :fun, 0},
               {ReachTest.Proto.Schema, :__impl__, 1},
               {ReachTest.Proto.Schema, :fun, 1},
               {ReachTest.Schema, :__struct__, 0},
               {ReachTest.Schema, :__struct__, 1}
             ]
    end

    test "leaves out the reflection functions of the other types when a schema's code makes such a call",
         %{client_protocols: client_protocols} do
      edges = [reach_reflection_edge({ReachTest.Proto.Schema, :fun, 1})]

      result = reach_schema_chunk_mfas(edges, client_protocols, [])

      assert result[ReachTest.Schema2] == [
               {ReachTest.Schema2, :__struct__, 0},
               {ReachTest.Schema2, :__struct__, 1}
             ]

      refute Enum.any?(result[ReachTest.Schema], &match?({ReachTest.Schema2, _name, _arity}, &1))
    end

    # TypeA is a struct with no reflection functions, and its implementation calls the helper.
    test "lists no reflection function for a type that is no Ecto schema", %{
      client_protocols: client_protocols
    } do
      edges = [reach_reflection_edge({ReachTest.ImplHelper, :fun, 0})]

      result = reach_schema_chunk_mfas(edges, client_protocols, [])

      refute {ReachTest.TypeA, :__changeset__, 0} in result[ReachTest.TypeA]
    end

    test "lists what each type's entries reach, sorted", %{
      call_graph: call_graph,
      client_protocols: client_protocols,
      entries_by_type: entries_by_type
    } do
      result = list_chunk_mfas_by_type(call_graph, entries_by_type, client_protocols, [])

      assert result == %{
               ReachTest.TypeA => [
                 {ReachTest.ImplHelper, :fun, 0},
                 {ReachTest.Proto.TypeA, :__impl__, 1},
                 {ReachTest.Proto.TypeA, :fun, 1},
                 {ReachTest.TypeA, :__struct__, 0},
                 {ReachTest.TypeA, :__struct__, 1}
               ],
               ReachTest.TypeB => [
                 {ReachTest.Proto.TypeB, :__impl__, 1},
                 {ReachTest.Proto.TypeB, :fun, 1},
                 {ReachTest.TypeB, :__struct__, 0},
                 {ReachTest.TypeB, :__struct__, 1},
                 {ReachTest.Unreached, :fun, 0}
               ]
             }
    end
  end

  describe "list_chunk_mfas_with_off_rules/5" do
    # Lists on the graph of reach_modules_with_format/2 with the given callees of the page's
    # template, of TypeB's implementation and of the pretty printer, and the given modules put in.
    # Returns the rules that are off, and whether TypeB's chunks and the page have the pretty printer.
    defp list_with_off_rules(
           callees,
           runtime_mfas \\ [],
           other_modules \\ %{},
           pausable_execution? \\ false
         ) do
      call_graph =
        callees
        |> Keyword.get(:page, [])
        |> reach_modules_with_format(Keyword.get(callees, :pretty, []))
        |> Map.put(
          ReachTest.Proto.TypeB,
          reach_impl(ReachTest.TypeB, Keyword.get(callees, :chunk, []))
        )
        |> Map.merge(other_modules)
        |> reach_full(pausable_execution?)

      {mfas_by_type, off_rules} =
        list_chunk_mfas_with_off_rules(
          call_graph,
          [ReachTest.Page],
          list_chunk_entries([ReachTest.Proto], call_graph.module_info_plt),
          MapSet.new([ReachTest.Proto]),
          runtime_mfas
        )

      page_mfas =
        call_graph
        |> remove_runtime_mfas!(runtime_mfas)
        |> turn_off_option_rules(off_rules.pages)
        |> list_page_mfas_with_analysis(ReachTest.Page)

      %{
        chunk?: @pretty_print in mfas_by_type[ReachTest.TypeB],
        chunk_rules: Enum.to_list(off_rules.chunks),
        page?: @pretty_print in page_mfas,
        page_rules: Enum.to_list(off_rules.pages)
      }
    end

    test "no rule is off when no code calls a guarded function by its name" do
      assert list_with_off_rules(page: [@light_format], chunk: [@light_format]) == %{
               chunk?: false,
               chunk_rules: [],
               page?: false,
               page_rules: []
             }
    end

    test "a call by name in the runtime turns the rule off for the pages and the chunks" do
      modules = %{ReachTest.Late => {%{}, [{:fun, 0, [@format_by_name]}]}}

      assert list_with_off_rules(
               [page: [@light_format], chunk: [@light_format]],
               [{ReachTest.Late, :fun, 0}],
               modules
             ) == %{
               chunk?: true,
               chunk_rules: [:pretty_print],
               page?: true,
               page_rules: [:pretty_print]
             }
    end

    test "a call by name in a chunk turns the rule off for the pages and the other chunks" do
      modules = %{
        ReachTest.Proto.TypeA => reach_impl(ReachTest.TypeA, [@format_by_name])
      }

      assert list_with_off_rules([page: [@light_format], chunk: [@light_format]], [], modules) ==
               %{
                 chunk?: true,
                 chunk_rules: [:pretty_print],
                 page?: true,
                 page_rules: [:pretty_print]
               }
    end

    test "a call by name in a page turns the rule off for the chunks only" do
      result = list_with_off_rules(page: [@format_by_name], chunk: [@light_format])

      assert result.chunk?
      assert result.chunk_rules == [:pretty_print]
      assert result.page_rules == []
    end

    # The page's init/3 names the component.
    test "a call by name in a component a server callback names counts as the page's" do
      modules = %{ReachTest.NamedHelper => {%{}, [{:fun, 0, [@format_by_name]}]}}
      result = list_with_off_rules([chunk: [@light_format]], [], modules)

      assert result.chunk?
      assert result.chunk_rules == [:pretty_print]
      assert result.page_rules == []
    end

    # The page's init/3 leads to the code that names the server, whose init/1 names the component.
    test "a call by name in a component only the callbacks of a server name doesn't count" do
      modules = %{
        ReachTest.GenServer =>
          {%{otp_callbacks: [init: 1]}, [{:init, 1, [ReachTest.ServerComponent]}]},
        ReachTest.Server => {%{}, [{:load, 0, [ReachTest.GenServer]}]},
        ReachTest.ServerComponent => {%{component?: true}, [{:template, 0, [@format_by_name]}]}
      }

      result = list_with_off_rules([chunk: [@light_format]], [], modules, true)

      refute result.chunk?
      assert result.chunk_rules == []
      assert result.page_rules == []
    end

    # The page's call turns the rule off for the chunks, and the code it brings into TypeB's makes a
    # call by name too.
    test "a call by name in the code a rule brings in counts" do
      result =
        list_with_off_rules(
          page: [@format_by_name],
          chunk: [@light_format],
          pretty: [@format_by_name]
        )

      assert result.chunk_rules == [:pretty_print]
      assert result.page_rules == [:pretty_print]
    end

    test "a guarded function in the runtime and its gated code in no bundle" do
      result = list_with_off_rules([chunk: [@format_by_name]], @format_mfas)

      assert result.chunk?
      assert result.page_rules == [:pretty_print]
    end

    # The page has the guarded function, and the runtime the one that makes the gated call.
    test "a guarded function in a page and the gated call in the runtime" do
      result =
        list_with_off_rules(
          [page: [{ReachTest.Late, :fun, 0}], chunk: [@format_by_name]],
          [{:io_lib_format, :print, 12}],
          %{
            ReachTest.Late => {%{}, [{:fun, 0, [@light_format]}]}
          }
        )

      assert result.page_rules == [:pretty_print]
      assert result.page?
    end
  end

  describe "list_client_protocols/4" do
    test "excludes a protocol called only by a function of another protocol" do
      graph =
        Digraph.new()
        |> Digraph.add_edge({Module14, :action, 3}, {String.Chars, :to_string, 1})
        |> Digraph.add_edge({String.Chars, :to_string, 1}, {Protocol1, :my_fun, 1})

      result = list_client_protocols(graph, [Module14], [], module_info_plt_fixture())

      assert String.Chars in result
      refute Protocol1 in result
    end

    # Whether the graph holds what such a function calls depends on what else calls it.
    test "excludes a protocol called only by a server-only function" do
      server_only_mfa = hd(server_only_mfas())

      graph =
        Digraph.new()
        |> Digraph.add_edge(Module15, {Module15, :action, 3})
        |> Digraph.add_edge({Module15, :action, 3}, server_only_mfa)
        |> Digraph.add_edge(server_only_mfa, {Protocol1, :my_fun, 1})

      result = list_client_protocols(graph, [], [Module15], module_info_plt_fixture())

      refute Protocol1 in result
    end

    test "excludes a protocol only a page's server callbacks call" do
      graph =
        Digraph.new()
        |> Digraph.add_edge({Module14, :command, 3}, {Protocol1, :my_fun, 1})
        |> Digraph.add_edge({Module14, :init, 3}, {Protocol1, :my_fun, 1})

      result = list_client_protocols(graph, [Module14], [], module_info_plt_fixture())

      refute Protocol1 in result
    end

    test "includes a protocol a component's client code calls" do
      graph =
        Digraph.new()
        |> Digraph.add_edge(Module15, {Module15, :action, 3})
        |> Digraph.add_edge({Module15, :action, 3}, {Protocol1, :my_fun, 1})

      result = list_client_protocols(graph, [], [Module15], module_info_plt_fixture())

      assert Protocol1 in result
    end

    test "includes a protocol a page's client code calls" do
      graph = Digraph.add_edge(Digraph.new(), {Module14, :action, 3}, {Protocol1, :my_fun, 1})

      result = list_client_protocols(graph, [Module14], [], module_info_plt_fixture())

      assert Protocol1 in result
    end

    test "includes a protocol the client code of a broadcast-referenced component calls" do
      graph =
        Digraph.new()
        |> Digraph.add_edge({Module13, :my_fun, 0}, {Realtime, :broadcast_action, 3})
        |> Digraph.add_edge({Module13, :my_fun, 0}, Module38)
        |> Digraph.add_edge(Module38, {Module38, :template, 0})
        |> Digraph.add_edge({Module38, :template, 0}, {Protocol1, :my_fun, 1})

      result = list_client_protocols(graph, [], [], module_info_plt_fixture())

      assert Protocol1 in result
    end

    test "includes a protocol the runtime's entry MFAs reach", %{full_call_graph: call_graph} do
      result =
        call_graph
        |> get_graph()
        |> list_client_protocols([], [], module_info_plt_fixture())

      assert Enumerable in result
      assert String.Chars in result
    end

    test "returns no protocol for a graph that calls none" do
      graph = Digraph.add_edge(Digraph.new(), {Module14, :action, 3}, {Module5, :my_fun, 0})

      assert list_client_protocols(graph, [Module14], [], module_info_plt_fixture()) ==
               MapSet.new()
    end
  end

  describe "list_page_entry_mfas/2" do
    test "with the module info PLT of the app" do
      assert list_page_entry_mfas(Module19, module_info_plt_fixture()) ==
               page_entry_mfas(Module19, Module20)
    end

    test "reads the layout from the PLT without calling the page" do
      page_module = Hologram.Test.Fixtures.Compiler.CallGraph.NoSuchPage
      module_info_plt = PLT.put(PLT.start(), page_module, %{layout_module: Module20})

      assert list_page_entry_mfas(page_module, module_info_plt) ==
               page_entry_mfas(page_module, Module20)
    end

    test "calls the page when the PLT has no entry for it" do
      assert list_page_entry_mfas(Module19, PLT.start()) == page_entry_mfas(Module19, Module20)
    end

    test "calls the page when there is no PLT" do
      assert list_page_entry_mfas(Module19, nil) == page_entry_mfas(Module19, Module20)
    end

    test "leaves out the route of an error page, read from the PLT without calling the page" do
      error_page = Hologram.Test.Fixtures.Compiler.CallGraph.NoSuchErrorPage
      module_info = %{error_statuses: :any, layout_module: Module20}
      module_info_plt = PLT.put(PLT.start(), error_page, module_info)

      assert list_page_entry_mfas(error_page, module_info_plt) ==
               error_page
               |> page_entry_mfas(Module20)
               |> List.delete({error_page, :__route__, 0})
    end

    test "asks the page whether it is an error page when the PLT does not say" do
      # Inline fixture used, because a file fixture would be an error page of the app the
      # compile.hologram Mix task tests compile.
      defmodule InlineErrorPageFixture do
        use Hologram.ErrorPage

        status 404

        layout Module20

        @impl Page
        def template do
          ~HOLO""
        end
      end

      expected =
        InlineErrorPageFixture
        |> page_entry_mfas(Module20)
        |> List.delete({InlineErrorPageFixture, :__route__, 0})

      assert list_page_entry_mfas(InlineErrorPageFixture, PLT.start()) == expected
      assert list_page_entry_mfas(InlineErrorPageFixture, nil) == expected

      module_info = %{error_statuses: nil, layout_module: nil, route: nil}
      module_info_plt = PLT.put(PLT.start(), InlineErrorPageFixture, module_info)
      assert list_page_entry_mfas(InlineErrorPageFixture, module_info_plt) == expected
    end
  end

  describe "list_modules_reaching/2" do
    setup %{empty_call_graph: call_graph} do
      call_graph
      |> add_edge({:module_1, :fun_a, 0}, {:module_2, :fun_b, 0})
      |> add_edge({:module_2, :fun_b, 0}, {:module_3, :fun_c, 0})
      |> add_edge({:module_4, :fun_d, 0}, :module_3)
      |> add_edge({:module_5, :fun_e, 0}, {:module_6, :fun_f, 0})
      # A page calling a protocol, the protocol dispatching to one implementation, and an ordinary
      # caller of that implementation.
      |> add_edge({:page_module, :template, 0}, {String.Chars, :to_string, 1})
      |> add_edge({String.Chars, :to_string, 1}, {StringCharsModule12, :to_string, 1})
      |> add_edge({:caller_module, :fun_g, 0}, {StringCharsModule12, :to_string, 1})

      :ok
    end

    test "returns the modules reaching the given modules, the given modules included", %{
      empty_call_graph: call_graph
    } do
      assert list_modules_reaching(call_graph, [:module_3]) ==
               MapSet.new([:module_1, :module_2, :module_3, :module_4])
    end

    test "includes a given module that has no vertices", %{empty_call_graph: call_graph} do
      assert list_modules_reaching(call_graph, [:module_3, :module_7]) ==
               MapSet.new([:module_1, :module_2, :module_3, :module_4, :module_7])
    end

    test "given no module, returns the empty set", %{empty_call_graph: call_graph} do
      assert list_modules_reaching(call_graph, []) == MapSet.new()
    end

    test "given no module, does not read the graph" do
      # A read of a stopped call graph exits, so the call returns only if it reads nothing.
      call_graph = CallGraph.start()
      CallGraph.stop(call_graph)

      assert list_modules_reaching(call_graph, []) == MapSet.new()
    end

    test "does not copy the graph out of the agent", %{empty_call_graph: call_graph} do
      reaching_modules =
        call_without_copying_graph(fn -> list_modules_reaching(call_graph, [:module_3]) end)

      assert reaching_modules == MapSet.new([:module_1, :module_2, :module_3, :module_4])
    end

    test "doesn't follow outgoing edges", %{empty_call_graph: call_graph} do
      assert list_modules_reaching(call_graph, [:module_2]) ==
               MapSet.new([:module_1, :module_2])
    end

    test "stops at a protocol's dispatch function", %{empty_call_graph: call_graph} do
      reaching_modules = list_modules_reaching(call_graph, [StringCharsModule12])

      assert MapSet.member?(reaching_modules, StringCharsModule12)
      refute MapSet.member?(reaching_modules, String.Chars)
      refute MapSet.member?(reaching_modules, :page_module)
    end

    test "follows a non-dispatch caller of the same module", %{empty_call_graph: call_graph} do
      reaching_modules = list_modules_reaching(call_graph, [StringCharsModule12])

      assert MapSet.member?(reaching_modules, :caller_module)
    end

    test "empty modules list", %{empty_call_graph: call_graph} do
      assert list_modules_reaching(call_graph, []) == MapSet.new()
    end
  end

  describe "list_page_impl_mfas/5" do
    test "lists what the implementation for a type the page's client code names reaches" do
      assert reach_impl_mfas(reach_modules()) == [
               {ReachTest.ImplHelper, :fun, 0},
               {ReachTest.Proto.TypeA, :__impl__, 1},
               {ReachTest.Proto.TypeA, :fun, 1}
             ]
    end

    test "lists the implementation for a type the page's server callbacks name" do
      modules =
        Map.put(
          reach_modules(),
          ReachTest.Server,
          {%{}, [{:load, 0, [ReachTest.Named, ReachTest.Plain, ReachTest.TypeB]}]}
        )

      assert {ReachTest.Proto.TypeB, :fun, 1} in reach_impl_mfas(modules)
    end

    test "lists the implementation for a type broadcast callers' code names" do
      modules =
        Map.put(reach_modules(), ReachTest.CallerHelper, {%{}, [{:fun, 0, [ReachTest.TypeB]}]})

      assert {ReachTest.Proto.TypeB, :fun, 1} in reach_impl_mfas(modules)
    end

    test "lists the implementation of a protocol only the runtime dispatches" do
      modules =
        Map.merge(reach_modules(), %{
          String.Chars =>
            {%{protocol?: true, protocol_functions: [to_string: 1]}, [{:to_string, 1, []}]},
          ReachTest.Chars.TypeA =>
            {%{
               protocol_implementation?: true,
               implementation_for: ReachTest.TypeA,
               implemented_protocol: String.Chars
             }, [{:__impl__, 1, []}, {:to_string, 1, []}]},
          ReachTest.Chars.Atom =>
            {%{
               protocol_implementation?: true,
               implementation_for: Atom,
               implemented_protocol: String.Chars
             }, [{:__impl__, 1, []}, {:to_string, 1, []}]}
        })

      result = reach_impl_mfas(modules)

      assert {String.Chars, :to_string, 1} in result
      assert {ReachTest.Chars.Atom, :to_string, 1} in result
      assert {ReachTest.Chars.TypeA, :to_string, 1} in result
    end

    test "lists the implementation of a protocol the page and the runtime both dispatch" do
      modules =
        Map.put(reach_modules(), Exception, {%{}, [{:message, 1, [{ReachTest.Proto, :fun, 1}]}]})

      assert {ReachTest.Proto.TypeA, :fun, 1} in reach_impl_mfas(modules)
    end

    test "lists the implementation for a type the runtime's code names" do
      modules = Map.put(reach_modules(), Exception, {%{}, [{:message, 1, [ReachTest.TypeB]}]})

      assert {ReachTest.Proto.TypeB, :fun, 1} in reach_impl_mfas(modules)
    end

    test "lists the implementation of a protocol a broadcast-referenced component calls" do
      modules =
        reach_modules()
        |> Map.merge(reach_proto3_modules())
        |> Map.merge(%{
          ReachTest.BroadcastComponent =>
            {%{component?: true}, [{:template, 0, [{ReachTest.Proto3, :fun, 1}]}]},
          ReachTest.CallerHelper => {%{}, [{:fun, 0, [ReachTest.BroadcastComponent]}]}
        })

      assert {ReachTest.Proto3.TypeA, :fun, 1} in reach_impl_mfas(modules)
    end

    test "lists the implementation for a type a broadcast-referenced component's server code names" do
      modules =
        Map.merge(reach_modules(), %{
          ReachTest.BroadcastComponent =>
            {%{component?: true}, [{:command, 3, [ReachTest.TypeB]}, {:template, 0, []}]},
          ReachTest.CallerHelper => {%{}, [{:fun, 0, [ReachTest.BroadcastComponent]}]}
        })

      assert {ReachTest.Proto.TypeB, :fun, 1} in reach_impl_mfas(modules)
    end

    test "follows a protocol first reached inside an entered implementation" do
      modules =
        reach_modules()
        |> Map.merge(reach_proto3_modules())
        |> Map.merge(%{
          ReachTest.Proto.TypeA => reach_impl(ReachTest.TypeA, [{ReachTest.Proto3, :fun, 1}]),
          ReachTest.Proto3.TypeB =>
            {%{
               protocol_implementation?: true,
               implementation_for: ReachTest.TypeB,
               implemented_protocol: ReachTest.Proto3
             }, [{:__impl__, 1, []}, {:fun, 1, []}]}
        })

      result = reach_impl_mfas(modules)

      assert {ReachTest.Proto3.TypeA, :fun, 1} in result
      refute {ReachTest.Proto3.TypeB, :fun, 1} in result
    end

    test "leaves out the implementation of a protocol nothing dispatches" do
      modules =
        Map.merge(reach_modules(), reach_proto3_modules())

      refute {ReachTest.Proto3.TypeA, :fun, 1} in reach_impl_mfas(modules)
    end

    test "leaves out the implementation for a type the page can't hold" do
      refute {ReachTest.Proto.TypeB, :fun, 1} in reach_impl_mfas(reach_modules())
    end

    test "enters the implementation for a type an entered implementation names" do
      modules =
        Map.put(
          reach_modules(),
          ReachTest.Proto.TypeA,
          {%{
             protocol_implementation?: true,
             implementation_for: ReachTest.TypeA,
             implemented_protocol: ReachTest.Proto
           }, [{:__impl__, 1, []}, {:fun, 1, [ReachTest.TypeB]}]}
        )

      result = reach_impl_mfas(modules)

      assert {ReachTest.TypeB, :__struct__, 0} in result
      assert {ReachTest.Proto.TypeB, :fun, 1} in result
    end

    test "lists a server-only function an implementation calls, and nothing it calls" do
      modules = reach_modules_with_sql_impl(ReachTest.Proto.TypeA, ReachTest.TypeA)
      result = reach_impl_mfas(modules)

      assert {ReachTest.Proto.TypeA, :fun, 1} in result
      assert {Hologram.DB, :sql, 1} in result

      refute {Hologram.DB, :sql, 3} in result
      refute {Postgrex, :query, 4} in result
      refute {DBConnection, :execute, 4} in result
    end

    test "takes in what the server callbacks of a component an implementation reaches name" do
      modules =
        Map.merge(reach_modules(), %{
          ReachTest.ImplComponent =>
            {%{component?: true}, [{:init, 3, [ReachTest.TypeB]}, {:template, 0, []}]},
          ReachTest.Proto.TypeA =>
            {%{
               protocol_implementation?: true,
               implementation_for: ReachTest.TypeA,
               implemented_protocol: ReachTest.Proto
             }, [{:__impl__, 1, []}, {:fun, 1, [ReachTest.ImplComponent]}]}
        })

      assert {ReachTest.Proto.TypeB, :fun, 1} in reach_impl_mfas(modules)
    end

    test "takes in a component the server callbacks of an implementation's component reference" do
      modules =
        Map.merge(reach_modules(), %{
          ReachTest.ImplComponent =>
            {%{component?: true}, [{:init, 3, [ReachTest.ServerComponent]}, {:template, 0, []}]},
          ReachTest.Proto.TypeA => reach_impl(ReachTest.TypeA, [ReachTest.ImplComponent]),
          ReachTest.ServerComponent =>
            {%{component?: true}, [{:init, 3, [ReachTest.TypeB]}, {:template, 0, []}]}
        })

      assert {ReachTest.Proto.TypeB, :fun, 1} in reach_impl_mfas(modules)
    end

    test "goes on while the components implementations reach open further implementations" do
      modules =
        Map.merge(reach_modules(), %{
          ReachTest.ImplComponent =>
            {%{component?: true}, [{:init, 3, [ReachTest.TypeB]}, {:template, 0, []}]},
          ReachTest.ImplComponent2 =>
            {%{component?: true}, [{:init, 3, [ReachTest.TypeC]}, {:template, 0, []}]},
          ReachTest.Proto.TypeA => reach_impl(ReachTest.TypeA, [ReachTest.ImplComponent]),
          ReachTest.Proto.TypeB => reach_impl(ReachTest.TypeB, [ReachTest.ImplComponent2]),
          ReachTest.Proto.TypeC => reach_impl(ReachTest.TypeC, []),
          ReachTest.TypeC => {%{struct?: true}, [{:__struct__, 0, []}, {:__struct__, 1, []}]}
        })

      assert {ReachTest.Proto.TypeC, :fun, 1} in reach_impl_mfas(modules)
    end

    test "leaves out what the page reaches without entering an implementation" do
      result = reach_impl_mfas(reach_modules())

      refute {ReachTest.Page, :template, 0} in result
      refute {ReachTest.Proto, :fun, 1} in result
      refute {ReachTest.TypeA, :__struct__, 0} in result
    end
  end

  describe "list_page_mfas/5" do
    setup %{full_call_graph: full_call_graph, runtime_mfas: runtime_mfas} do
      page_module_22_mfas =
        full_call_graph
        |> CallGraph.clone()
        |> remove_runtime_mfas!(runtime_mfas)
        |> list_page_mfas_with_analysis(Module22)

      [page_module_22_mfas: page_module_22_mfas]
    end

    test "includes action/3, template/0 and other MFAs that should be included", %{
      module_info_plt: module_info_plt
    } do
      module_14_ir = IR.for_module(Module14)
      module_15_ir = IR.for_module(Module15)
      module_16_ir = IR.for_module(Module16)

      call_graph = start(module_info_plt: module_info_plt)

      result =
        call_graph
        |> build(module_14_ir)
        |> build(module_15_ir)
        |> build(module_16_ir)
        |> list_page_mfas_with_analysis(Module14)

      assert result == [
               {Enum, :reverse, 1},
               {Enum, :to_list, 1},
               {Module14, :__derived__, 0},
               {Module14, :__layout_module__, 0},
               {Module14, :__layout_props__, 0},
               {Module14, :__params__, 0},
               {Module14, :__route__, 0},
               {Module14, :__state__, 0},
               {Module14, :action, 3},
               {Module14, :template, 0},
               {Module15, :__derived__, 0},
               {Module15, :__props__, 0},
               {Module15, :__state__, 0},
               {Module15, :action, 3},
               {Module15, :init, 2},
               {Module15, :template, 0},
               {Module16, :my_fun_16a, 2},
               {Kernel, :inspect, 1},
               {:erlang, :hd, 1}
             ]
    end

    test "includes the function Protocol.UndefinedError's message calls, without the implementations it names",
         %{full_call_graph: full_call_graph, runtime_mfas: runtime_mfas} do
      result =
        full_call_graph
        |> CallGraph.clone()
        |> remove_runtime_mfas!(runtime_mfas)
        |> add_edge({Module14, :template, 0}, {Protocol1, :my_fun, 1})
        |> list_page_mfas_with_analysis(Module14)

      assert {Protocol1, :impl_for!, 1} in result
      assert {Protocol1, :__protocol__, 1} in result

      # The page doesn't use the struct type.
      refute {Module.safe_concat(Protocol1, Struct1), :my_fun, 1} in result
    end

    test "excludes Hex MFAs" do
      module_17_ir = IR.for_module(Module17)

      call_graph = start(module_info_plt: module_info_plt_fixture())
      build(call_graph, module_17_ir)
      add_edge(call_graph, {Module17, :action, 3}, {Hex, :start, 2})
      add_edge(call_graph, {Module17, :action, 3}, {Hex, :version, 0})

      result = list_page_mfas_with_analysis(call_graph, Module17)

      assert {Module18, :my_fun_18, 2} in result

      refute {Hex, :start, 2} in result
      refute {Hex, :version, 0} in result
    end

    test "excludes Hex.* MFAs" do
      module_17_ir = IR.for_module(Module17)

      call_graph = start(module_info_plt: module_info_plt_fixture())
      build(call_graph, module_17_ir)
      add_edge(call_graph, {Module17, :action, 3}, {Hex.API, :request, 4})
      add_edge(call_graph, {Module17, :action, 3}, {Hex.Registry.Server, :versions, 2})

      result = list_page_mfas_with_analysis(call_graph, Module17)

      assert {Module18, :my_fun_18, 2} in result

      refute {Hex.API, :request, 4} in result
      refute {Hex.Registry.Server, :versions, 2} in result
    end

    test "excludes Hex implementations for Inspect and String.Chars protocols" do
      module_17_ir = IR.for_module(Module17)

      call_graph = start(module_info_plt: module_info_plt_fixture())
      build(call_graph, module_17_ir)

      result = list_page_mfas_with_analysis(call_graph, Module17)

      assert {Module18, :my_fun_18, 2} in result

      assert {Inspect.Integer, :__impl__, 1} in result
      assert {Inspect.Integer, :inspect, 2} in result

      refute {Inspect.Hex.Solver.PackageRange, :__impl__, 1} in result
      refute {Inspect.Hex.Solver.PackageRange, :inspect, 2} in result

      assert {String.Chars.Integer, :__impl__, 1} in result
      assert {String.Chars.Integer, :to_string, 1} in result

      refute {String.Chars.Hex.Solver.PackageRange, :__impl__, 1} in result
      refute {String.Chars.Hex.Solver.PackageRange, :to_string, 1} in result
    end

    test "excludes protocol implementations whose concrete type is not reachable", %{
      full_call_graph: full_call_graph
    } do
      result =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module17, :template, 0}, {String.Chars, :to_string, 1})
        |> list_page_mfas_with_analysis(Module17)

      refute {StringCharsModule12, :__impl__, 1} in result
      refute {StringCharsModule12, :to_string, 1} in result
    end

    test "excludes protocol implementations whose concrete type is reachable", %{
      full_call_graph: full_call_graph
    } do
      result =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module17, :template, 0}, {String.Chars, :to_string, 1})
        |> add_edge({Module17, :template, 0}, {Module12, :__struct__, 1})
        |> list_page_mfas_with_analysis(Module17)

      refute {StringCharsModule12, :__impl__, 1} in result
      refute {StringCharsModule12, :to_string, 1} in result
    end

    test "reads an implementation target from the PLT without calling the implementation", %{
      full_call_graph: full_call_graph
    } do
      impl = Hologram.Test.Fixtures.Compiler.CallGraph.NoSuchImpl

      module_info_plt = PLT.clone(module_info_plt_fixture())

      PLT.put(module_info_plt, impl, %{
        protocol_implementation?: true,
        implementation_for: Integer
      })

      call_graph = %{CallGraph.clone(full_call_graph) | module_info_plt: module_info_plt}

      result =
        call_graph
        |> add_edge({Module17, :template, 0}, {String.Chars, :to_string, 1})
        |> add_edge({String.Chars, :to_string, 1}, {impl, :__impl__, 1})
        |> add_edge({String.Chars, :to_string, 1}, {impl, :to_string, 1})
        |> list_page_mfas_with_analysis(Module17)

      assert {impl, :__impl__, 1} in result
      assert {impl, :to_string, 1} in result
    end

    test "excludes protocol implementations whose type is created only in server init", %{
      full_call_graph: full_call_graph
    } do
      result =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module17, :template, 0}, {String.Chars, :to_string, 1})
        |> add_edge({Module17, :init, 3}, Module12)
        |> list_page_mfas_with_analysis(Module17)

      refute {StringCharsModule12, :__impl__, 1} in result
      refute {StringCharsModule12, :to_string, 1} in result
    end

    test "excludes protocol implementations whose type is created only in commands", %{
      full_call_graph: full_call_graph
    } do
      result =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module17, :template, 0}, {String.Chars, :to_string, 1})
        |> add_edge({Module17, :command, 3}, Module12)
        |> list_page_mfas_with_analysis(Module17)

      refute {StringCharsModule12, :__impl__, 1} in result
      refute {StringCharsModule12, :to_string, 1} in result
    end

    test "excludes protocol implementations unlocked transitively by server-created types", %{
      full_call_graph: full_call_graph
    } do
      struct_1_impl = Module.safe_concat(Protocol1, Struct1)

      # Struct1 is created only in server init and its Protocol1 implementation code
      # creates Module12. Neither implementation is listed: an implementation for a
      # struct type is in no page bundle.
      result =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module17, :template, 0}, {Protocol1, :my_fun, 1})
        |> add_edge({Module17, :template, 0}, {String.Chars, :to_string, 1})
        |> add_edge({Module17, :init, 3}, Struct1)
        |> add_edge({struct_1_impl, :my_fun, 1}, Module12)
        |> list_page_mfas_with_analysis(Module17)

      refute {struct_1_impl, :__impl__, 1} in result
      refute {struct_1_impl, :my_fun, 1} in result

      refute {StringCharsModule12, :__impl__, 1} in result
      refute {StringCharsModule12, :to_string, 1} in result
    end

    test "excludes MFAs reachable only from server-executed code", %{
      full_call_graph: full_call_graph
    } do
      result =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module17, :init, 3}, {Module13, :my_fun, 0})
        |> add_edge({Module17, :command, 3}, {Module13, :my_fun, 0})
        |> list_page_mfas_with_analysis(Module17)

      refute {Module13, :my_fun, 0} in result
    end

    test "includes client MFAs of a component referenced only in server init", %{
      full_call_graph: full_call_graph
    } do
      result =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module17, :init, 3}, Module15)
        |> list_page_mfas_with_analysis(Module17)

      assert {Module15, :__props__, 0} in result
      assert {Module15, :__state__, 0} in result
      assert {Module15, :action, 3} in result
      assert {Module15, :init, 2} in result
      assert {Module15, :template, 0} in result
    end

    test "includes client MFAs of a component referenced only in commands", %{
      full_call_graph: full_call_graph
    } do
      result =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module17, :command, 3}, Module15)
        |> list_page_mfas_with_analysis(Module17)

      assert {Module15, :__props__, 0} in result
      assert {Module15, :__state__, 0} in result
      assert {Module15, :action, 3} in result
      assert {Module15, :init, 2} in result
      assert {Module15, :template, 0} in result
    end

    test "excludes client MFAs of a page module referenced only in server code", %{
      full_call_graph: full_call_graph
    } do
      result =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module17, :init, 3}, Module14)
        |> add_edge({Module17, :command, 3}, Module14)
        |> list_page_mfas_with_analysis(Module17)

      refute {Module14, :action, 3} in result
      refute {Module14, :template, 0} in result
    end

    test "includes client MFAs of a component referenced in a server-referenced component's own server callbacks",
         %{full_call_graph: full_call_graph} do
      result =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module17, :init, 3}, Module15)
        |> add_edge({Module15, :command, 3}, Module4)
        |> list_page_mfas_with_analysis(Module17)

      assert {Module4, :__props__, 0} in result
      assert {Module4, :__state__, 0} in result
      assert {Module4, :action, 3} in result
      assert {Module4, :init, 2} in result
      assert {Module4, :template, 0} in result
    end

    test "excludes protocol implementations whose type is created in a server-referenced component's server code",
         %{full_call_graph: full_call_graph} do
      result =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module17, :template, 0}, {String.Chars, :to_string, 1})
        |> add_edge({Module17, :init, 3}, Module15)
        |> add_edge({Module15, :init, 3}, Module12)
        |> list_page_mfas_with_analysis(Module17)

      refute {StringCharsModule12, :__impl__, 1} in result
      refute {StringCharsModule12, :to_string, 1} in result
    end

    test "treats components reached from a server-referenced component's client code as templatables",
         %{full_call_graph: full_call_graph} do
      # Module17's server init references Module15, whose template statically renders
      # Module4, whose own server init creates Module12 and names Module24 - so both count as
      # types of the page, and the reflection functions of Module24, an Ecto schema, follow.
      # Module12's struct functions and its String.Chars implementation do not: what a struct
      # type needs is in no page bundle.
      result =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module17, :template, 0}, {String.Chars, :to_string, 1})
        |> add_edge({Module17, :init, 3}, Module15)
        |> add_edge({Module15, :template, 0}, Module4)
        |> add_edge({Module4, :init, 3}, Module12)
        |> add_edge({Module4, :init, 3}, Module24)
        |> list_page_mfas_with_analysis(Module17)

      assert {Module24, :__changeset__, 0} in result
      assert {Module24, :__schema__, 1} in result
      assert {Module24, :__schema__, 2} in result

      refute {Module12, :__struct__, 0} in result
      refute {Module12, :__struct__, 1} in result

      refute {StringCharsModule12, :__impl__, 1} in result
      refute {StringCharsModule12, :to_string, 1} in result
    end

    test "includes reflection MFAs reachable from server inits of components used by the page", %{
      page_module_22_mfas: result
    } do
      assert {Module24, :__changeset__, 0} in result
      assert {Module24, :__schema__, 1} in result
      assert {Module24, :__schema__, 2} in result

      assert {Module27, :__changeset__, 0} in result
      assert {Module27, :__schema__, 1} in result
      assert {Module27, :__schema__, 2} in result

      assert {Module30, :__changeset__, 0} in result
      assert {Module30, :__schema__, 1} in result
      assert {Module30, :__schema__, 2} in result

      assert {Module32, :__changeset__, 0} in result
      assert {Module32, :__schema__, 1} in result
      assert {Module32, :__schema__, 2} in result

      assert {Module35, :__changeset__, 0} in result
      assert {Module35, :__schema__, 1} in result
      assert {Module35, :__schema__, 2} in result
    end

    # The structs are created in the server inits of the page, of its layout and of the components
    # they use. Their struct functions ship in the types' chunks.
    test "lists no struct functions of the struct types created in server inits of components used by the page",
         %{page_module_22_mfas: result} do
      for struct_type <- [Module25, Module28, Module31, Module33, Module36, Module37] do
        refute {struct_type, :__struct__, 0} in result
        refute {struct_type, :__struct__, 1} in result
      end
    end

    # A struct literal in client code is a call of the type's __struct__/1. The page preloads the
    # type's chunks, which hold it.
    test "lists no struct functions of a struct type the page's client code builds", %{
      full_call_graph: full_call_graph
    } do
      call_graph =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module14, :action, 3}, {Module25, :__struct__, 1})

      result = list_page_mfas_with_analysis(call_graph, Module14)

      refute {Module25, :__struct__, 0} in result
      refute {Module25, :__struct__, 1} in result

      assert Module25 in list_page_types_with_analysis(call_graph, Module14)
    end

    # A struct module's vertex has an edge to each of its struct functions.
    test "lists no struct functions of a struct type the page's client code names", %{
      full_call_graph: full_call_graph
    } do
      call_graph =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module14, :action, 3}, Module25)

      result = list_page_mfas_with_analysis(call_graph, Module14)

      refute {Module25, :__struct__, 0} in result
      refute {Module25, :__struct__, 1} in result

      assert Module25 in list_page_types_with_analysis(call_graph, Module14)
    end

    test "removes duplicate reflection MFAs reachable from server inits of components used by the page",
         %{page_module_22_mfas: result} do
      assert Enum.count(result, &(&1 == {Module32, :__changeset__, 0})) == 1
      assert Enum.count(result, &(&1 == {Module32, :__schema__, 1})) == 1
      assert Enum.count(result, &(&1 == {Module32, :__schema__, 2})) == 1
    end

    test "results are deduped", %{page_module_22_mfas: result} do
      assert result == Enum.uniq(result)
    end

    test "results are sorted", %{page_module_22_mfas: result} do
      assert result == Enum.sort(result)
    end

    test "computes and keeps the analyses of the templatables the PLT does not hold", %{
      module_info_plt: module_info_plt
    } do
      call_graph =
        [module_info_plt: module_info_plt]
        |> start()
        |> build(IR.for_module(Module14))
        |> build(IR.for_module(Module15))
        |> build(IR.for_module(Module16))

      graph = CallGraph.get_graph(call_graph)
      analyses = PLT.start()

      list_page_mfas(graph, Module14, analyses, module_info_plt)

      expected =
        server_callback_analysis_by_templatable(graph, [Module14, Module15], module_info_plt)

      assert PLT.get(analyses, Module14) == {:ok, expected[Module14]}
      assert PLT.get(analyses, Module15) == {:ok, expected[Module15]}
    end

    test "reads a kept analysis instead of computing one", %{module_info_plt: module_info_plt} do
      call_graph =
        [module_info_plt: module_info_plt]
        |> start()
        |> build(IR.for_module(Module14))
        |> build(IR.for_module(Module15))
        |> build(IR.for_module(Module16))

      # No walk of Module14's server callbacks finds this component, so its client MFAs are listed
      # only when the kept analysis is read.
      kept_analysis = %{
        dispatch_types: MapSet.new(),
        server_referenced_components: [Module38]
      }

      analyses = PLT.start(items: [{Module14, kept_analysis}])

      result =
        call_graph
        |> build(IR.for_module(Module38))
        |> CallGraph.get_graph()
        |> list_page_mfas(Module14, analyses, module_info_plt)

      assert {Module38, :template, 0} in result
    end

    test "lists the reflection functions of the types the page reaches, when no gate is given", %{
      page_module_22_mfas: result
    } do
      # Module24 is an Ecto schema put into state by the page's init/3, Module21 one no templatable
      # of the page reaches.
      assert {Module24, :__changeset__, 0} in result
      assert {Module24, :__schema__, 1} in result
      assert {Module24, :__schema__, 2} in result

      refute {Module21, :__changeset__, 0} in result
      refute {Module21, :__schema__, 1} in result
      refute {Module21, :__schema__, 2} in result
    end

    test "lists the reflection functions of the types created in command/3", %{
      full_call_graph: full_call_graph,
      runtime_mfas: runtime_mfas
    } do
      result =
        full_call_graph
        |> CallGraph.clone()
        |> remove_runtime_mfas!(runtime_mfas)
        |> add_edge({Module22, :command, 3}, Module21)
        |> list_page_mfas_with_analysis(Module22)

      assert {Module21, :__changeset__, 0} in result
      assert {Module21, :__schema__, 1} in result
      assert {Module21, :__schema__, 2} in result

      # An Ecto schema is a struct type too, and its struct functions ship in its chunks.
      refute {Module21, :__struct__, 0} in result
      refute {Module21, :__struct__, 1} in result
    end

    test "lists no reflection functions for the built-in types", %{page_module_22_mfas: result} do
      refute {Map, :__struct__, 0} in result
      refute {Atom, :__struct__, 0} in result
    end

    test "doesn't list indirect calls", %{
      full_call_graph: full_call_graph,
      runtime_mfas: runtime_mfas
    } do
      mfa = {Module22, :template, 0}
      call_graph = CallGraph.clone(full_call_graph)

      result_before =
        call_graph
        |> remove_runtime_mfas!(runtime_mfas)
        |> list_page_mfas_with_analysis(Module22)

      assert mfa in result_before

      result =
        call_graph
        |> add_edge(mfa, {:indirect_call, mfa, {nil, :build, 1}, [:other]})
        |> list_page_mfas_with_analysis(Module22)

      assert result == result_before
    end

    test "lists no reflection functions the gate closes", %{
      full_call_graph: full_call_graph,
      runtime_mfas: runtime_mfas
    } do
      result =
        full_call_graph
        |> CallGraph.clone()
        |> remove_runtime_mfas!(runtime_mfas)
        |> list_page_mfas_with_gate(Module43, %{
          beam_elixir_modules: MapSet.new(),
          held_types: MapSet.new(),
          ir_plt: PLT.start(),
          pausable_execution?: false,
          runtime: %{
            exception_message_callers: [],
            exposed: %{},
            indirect_calls: [],
            open: MapSet.new(),
            page_callers: %{},
            struct_impls: []
          }
        })

      refute {Module24, :__changeset__, 0} in result
      refute {Module24, :__schema__, 1} in result
      refute {Module24, :__schema__, 2} in result
      refute {Module24, :__struct__, 0} in result
      refute {Module25, :__struct__, 0} in result
      refute {Module25, :__struct__, 1} in result
    end

    test "lists the reflection functions the page's client code opens", %{
      full_call_graph: full_call_graph,
      runtime_mfas: runtime_mfas
    } do
      # Module44's action calls __changeset__/0 on a module it does not name; the types come from
      # the inits of the page (Module24, Module25) and of its layout (Module32, Module33).
      result =
        full_call_graph
        |> CallGraph.clone()
        |> remove_runtime_mfas!(runtime_mfas)
        |> list_page_mfas_with_gate(Module44, %{
          beam_elixir_modules: MapSet.new(),
          held_types: MapSet.new(),
          ir_plt: PLT.start(),
          pausable_execution?: false,
          runtime: %{
            exception_message_callers: [],
            exposed: %{},
            indirect_calls: [],
            open: MapSet.new(),
            page_callers: %{},
            struct_impls: []
          }
        })

      assert {Module24, :__changeset__, 0} in result
      assert {Module32, :__changeset__, 0} in result

      refute {Module24, :__schema__, 1} in result
      refute {Module24, :__struct__, 0} in result
      refute {Module25, :__struct__, 0} in result
      refute {Module33, :__struct__, 0} in result
    end

    test "lists the reflection functions the runtime opens", %{
      full_call_graph: full_call_graph,
      runtime_mfas: runtime_mfas
    } do
      result =
        full_call_graph
        |> CallGraph.clone()
        |> remove_runtime_mfas!(runtime_mfas)
        |> list_page_mfas_with_gate(Module43, %{
          beam_elixir_modules: MapSet.new(),
          held_types: MapSet.new(),
          ir_plt: PLT.start(),
          pausable_execution?: false,
          runtime: %{
            exception_message_callers: [],
            exposed: %{},
            indirect_calls: [],
            open: MapSet.new([{:__schema__, 1}]),
            page_callers: %{},
            struct_impls: []
          }
        })

      assert {Module24, :__schema__, 1} in result

      refute {Module24, :__changeset__, 0} in result
      refute {Module24, :__schema__, 2} in result
    end

    test "includes the OTP callbacks and child_spec/1 of a module the client code names" do
      call_graph = otp_call_graph_fixture()
      build(call_graph, IR.for_module(Module14))
      build(call_graph, IR.for_module(Module15))
      add_edge(call_graph, {Module14, :action, 3}, Module61)

      result = list_page_mfas_with_analysis(call_graph, Module14)

      # A supervisor can add args to the ones in the child spec. Only start_link/1 exists.
      start_functions = for arity <- 1..8, do: {Module61, :start_link, arity}
      module_61_mfas = Enum.filter(result, &(elem(&1, 0) == Module61))

      assert module_61_mfas -- start_functions == [
               {Module61, :child_spec, 1},
               {Module61, :handle_call, 3},
               {Module61, :handle_cast, 2},
               {Module61, :handle_info, 2},
               {Module61, :init, 1},
               {Module61, :terminate, 2}
             ]

      assert start_functions -- module_61_mfas == []
    end

    test "includes what an Agent runs", %{ir_plt: ir_plt} do
      result = otp_page_mfas([{Agent, :start_link, 1}, {Agent, :get, 2}], ir_plt)

      for mfa <- [
            {Agent.Server, :handle_call, 3},
            {Agent.Server, :handle_cast, 2},
            {Agent.Server, :init, 1},
            {:gen_server, :init_it, 6},
            {:gen_server, :system_get_state, 1}
          ] do
        assert mfa in result
      end
    end

    # The code of tasks comes from the child specs in DynamicSupervisor.handle_call/3 that a
    # Task.Supervisor gets, whose start functions have their args in a variable.
    test "includes what a DynamicSupervisor runs, with the code of tasks", %{ir_plt: ir_plt} do
      mfas = [{DynamicSupervisor, :start_link, 1}, {DynamicSupervisor, :start_child, 2}]
      result = otp_page_mfas(mfas, ir_plt)

      for mfa <- [
            {DynamicSupervisor, :handle_call, 3},
            {DynamicSupervisor, :handle_info, 2},
            {DynamicSupervisor, :init, 1},
            {DynamicSupervisor, :terminate, 2},
            {Supervisor.Default, :init, 1},
            {Task.Supervised, :start_link, 2},
            {Task.Supervised, :start_link, 3}
          ] do
        assert mfa in result
      end
    end

    test "includes what a DynamicSupervisor started with a module runs", %{ir_plt: ir_plt} do
      result = otp_page_mfas([{DynamicSupervisor, :start_link, 3}, Module61], ir_plt)

      for mfa <- [
            {DynamicSupervisor, :handle_call, 3},
            {DynamicSupervisor, :init, 1},
            {Module61, :init, 1}
          ] do
        assert mfa in result
      end
    end

    test "includes what a Supervisor started with a list of children runs", %{ir_plt: ir_plt} do
      result = otp_page_mfas([{Supervisor, :start_link, 2}], ir_plt)

      for mfa <- [
            {Supervisor.Default, :init, 1},
            {:supervisor, :handle_call, 3},
            {:supervisor, :init, 1}
          ] do
        assert mfa in result
      end
    end

    test "includes what a Task.Supervisor and its tasks run", %{ir_plt: ir_plt} do
      for start_mfa <- [
            {Task.Supervisor, :async_nolink, 2},
            {Task.Supervisor, :start_child, 2}
          ] do
        result = otp_page_mfas([{Task.Supervisor, :start_link, 1}, start_mfa], ir_plt)

        for mfa <- [
              {DynamicSupervisor, :handle_call, 3},
              {Task.Supervised, :noreply, 4},
              {Task.Supervised, :reply, 3},
              {Task.Supervised, :start_link, 2},
              {Task.Supervised, :start_link, 3},
              {Task.Supervisor, :init, 1}
            ] do
          assert mfa in result
        end
      end
    end

    test "includes no code of supervisors when the page only starts a task", %{ir_plt: ir_plt} do
      result = otp_page_mfas([{Task, :async, 1}, {Task, :await, 1}], ir_plt)

      assert {Task.Supervised, :reply, 3} in result

      supervisor_modules = [DynamicSupervisor, Supervisor, Task.Supervisor, :supervisor]
      assert Enum.filter(result, &(elem(&1, 0) in supervisor_modules)) == []
    end

    test "includes no child_spec/1 of a module that the page only calls", %{ir_plt: ir_plt} do
      result = otp_page_mfas([{Module71, :my_fun, 0}], ir_plt)

      assert {Task, :async, 1} in result
      refute {Task, :child_spec, 1} in result
    end

    test "includes the children of a supervisor, one in each form", %{ir_plt: ir_plt} do
      result = otp_page_mfas([Module62], ir_plt)

      for mfa <- [
            {Module61, :child_spec, 1},
            {Module61, :handle_call, 3},
            {Module61, :init, 1},
            {Module62, :init, 1},
            {Module63, :child_spec, 1},
            {Module63, :start_link, 1},
            {Module64, :start, 2},
            {Module66, :child_spec, 1},
            {Module66, :start_link, 1},
            {Agent.Server, :init, 1}
          ] do
        assert mfa in result
      end
    end

    test "includes the children a supervisor gets by variables, branches and functions, and with added args",
         %{ir_plt: ir_plt} do
      result = otp_page_mfas([Module68, {Module68, :start_dynamic_child, 1}], ir_plt)

      for mfa <- [
            {Module63, :child_spec, 1},
            {Module63, :start_link, 1},
            {Module64, :start, 2},
            {Module66, :child_spec, 1},
            {Module66, :start_link, 1},
            {Module69, :child_spec, 1},
            {Module69, :start_link, 1},
            {Module70, :start_link, 2}
          ] do
        assert {mfa, mfa in result} == {mfa, true}
      end
    end

    test "includes a function whose name doesn't start with start only when a child spec starts it",
         %{ir_plt: ir_plt} do
      result = otp_page_mfas([{Module74, :my_fun, 1}], ir_plt)

      assert {Module75, :in_child_spec, 1} in result

      for function <- [:in_call, :in_tuple], arity <- 0..8 do
        refute {Module75, function, arity} in result
      end
    end

    test "includes what a function run by another one runs, with pausable execution off", %{
      ir_plt: ir_plt
    } do
      result = otp_page_mfas([{Module72, :my_fun, 1}], ir_plt, false)

      for mfa <- [
            {Module73, :applied, 1},
            {Module73, :dispatched, 2},
            {Module73, :run_by_apply, 1},
            {Module73, :timed, 1}
          ] do
        assert {mfa, mfa in result} == {mfa, true}
      end

      refute {Module73, :not_run, 1} in result
    end

    test "gets nothing more from a module with OTP callbacks that only command/3 names" do
      call_graph = otp_call_graph_fixture()
      build(call_graph, IR.for_module(Module4))
      build(call_graph, IR.for_module(Module14))
      build(call_graph, IR.for_module(Module15))
      result_before = list_page_mfas_with_analysis(call_graph, Module14)

      add_edge(call_graph, {Module14, :command, 3}, Module61)

      assert list_page_mfas_with_analysis(call_graph, Module14) == result_before
    end

    # In the tests below, the page calls ReachTest.Proto and holds TypeA, and the runtime calls
    # ReachTest.Proto3 when that is among its functions. The page can also hold the schema.

    test "lists the reflection functions a struct's implementation of a runtime protocol opens" do
      edges = [reach_reflection_edge({ReachTest.Proto3.TypeA, :fun, 1})]
      result = reach_gate_mfas(edges, [{ReachTest.Proto3, :fun, 1}])

      assert {ReachTest.Schema, :__changeset__, 0} in result
      refute {ReachTest.Schema, :__schema__, 1} in result
      refute {ReachTest.Schema, :__schema__, 2} in result
    end

    test "lists the reflection functions a helper of a runtime protocol's implementation opens" do
      edges = [
        {{ReachTest.Proto3.TypeA, :fun, 1}, {ReachTest.Unreached, :other_fun, 0}},
        reach_reflection_edge({ReachTest.Unreached, :other_fun, 0})
      ]

      assert {ReachTest.Schema, :__changeset__, 0} in reach_gate_mfas(edges, [
               {ReachTest.Proto3, :fun, 1}
             ])
    end

    test "lists the reflection functions an implementation of a protocol only the page calls opens" do
      # ReachTest.Proto.TypeA calls the helper.
      edges = [reach_reflection_edge({ReachTest.ImplHelper, :fun, 0})]

      assert {ReachTest.Schema, :__changeset__, 0} in reach_gate_mfas(edges, [])
    end

    test "lists the reflection functions the implementation for a type any page can hold opens" do
      edges = [reach_reflection_edge({ReachTest.Proto.TypeB, :fun, 1})]
      held_types = MapSet.new([ReachTest.TypeB])

      assert {ReachTest.Schema, :__changeset__, 0} in reach_gate_mfas(edges, [],
               held_types: held_types
             )
    end

    test "lists no reflection functions of an Ecto schema only the gate's held types bring" do
      edges = [reach_reflection_edge({ReachTest.ImplHelper, :fun, 0})]

      result =
        reach_gate_mfas(edges, [],
          held_types: MapSet.new([ReachTest.Schema2]),
          modules: %{ReachTest.Schema2 => reach_schema()}
        )

      assert {ReachTest.Schema, :__changeset__, 0} in result
      refute {ReachTest.Schema2, :__changeset__, 0} in result
    end

    # The runtime calls the implementation with a value of its own, whatever the page's code passes.
    test "opens a runtime protocol's implementation the page also calls with a named module" do
      impl_mfa = {ReachTest.Proto3.TypeA, :fun, 1}
      page_mfa = {ReachTest.Page, :template, 0}
      edges = [{page_mfa, impl_mfa}, reach_reflection_edge(impl_mfa, {:param, 0})]
      opts = [ir_plt: reach_caller_ir_plt(impl_mfa)]

      refute {ReachTest.Schema, :__changeset__, 0} in reach_gate_mfas(edges, [], opts)

      assert {ReachTest.Schema, :__changeset__, 0} in reach_gate_mfas(
               edges,
               [{ReachTest.Proto3, :fun, 1}],
               opts
             )
    end

    test "follows the indirect calls of a struct's implementation" do
      build_mfa = {ReachTest.Builder, :build, 1}
      impl_mfa = {ReachTest.Proto3.TypeA, :fun, 1}
      page_mfa = {ReachTest.Page, :template, 0}

      # The page passes the function a module written in the code, which keeps its call closed.
      edges = [{page_mfa, build_mfa}, reach_reflection_edge(build_mfa, {:param, 0})]
      indirect_edge = {impl_mfa, {:indirect_call, impl_mfa, {nil, :build, 1}, [:other]}}
      runtime_mfas = [{ReachTest.Proto3, :fun, 1}]
      opts = [ir_plt: reach_caller_ir_plt(build_mfa)]

      refute {ReachTest.Schema, :__changeset__, 0} in reach_gate_mfas(edges, runtime_mfas, opts)

      assert {ReachTest.Schema, :__changeset__, 0} in reach_gate_mfas(
               [indirect_edge | edges],
               runtime_mfas,
               opts
             )
    end

    test "lists the reflection functions of the types a component only an implementation reaches holds" do
      impl_mfa = {ReachTest.Proto3.TypeA, :fun, 1}

      edges = [
        reach_reflection_edge(impl_mfa),
        {impl_mfa, {ReachTest.ImplComponent, :template, 0}}
      ]

      modules = %{
        ReachTest.ImplComponent =>
          {%{component?: true}, [{:init, 3, [ReachTest.Schema2]}, {:template, 0, []}]},
        ReachTest.Schema2 => reach_schema()
      }

      result = reach_gate_mfas(edges, [{ReachTest.Proto3, :fun, 1}], modules: modules)

      assert {ReachTest.Schema2, :__changeset__, 0} in result
      refute {ReachTest.ImplComponent, :template, 0} in result
    end

    test "lists no reflection functions only the implementation for a type the page can't hold opens" do
      edges = [reach_reflection_edge({ReachTest.Proto.TypeB, :fun, 1})]

      refute {ReachTest.Schema, :__changeset__, 0} in reach_gate_mfas(edges, [
               {ReachTest.Proto, :fun, 1}
             ])
    end

    test "lists no reflection functions only an implementation of a protocol nothing calls opens" do
      edges = [reach_reflection_edge({ReachTest.Proto3.TypeA, :fun, 1})]

      refute {ReachTest.Schema, :__changeset__, 0} in reach_gate_mfas(edges, [])
    end

    test "lists none of the functions of the struct implementations the gate reads" do
      edges = [reach_reflection_edge({ReachTest.Proto3.TypeA, :fun, 1})]

      result = reach_gate_mfas(edges, [{ReachTest.Proto3, :fun, 1}])

      impl_modules = [ReachTest.ImplHelper, ReachTest.Proto.TypeA, ReachTest.Proto3.TypeA]

      refute Enum.any?(result, fn {module, _function, _arity} -> module in impl_modules end)
    end

    # In the tests below, the page's init/3 names ReachTest.Error too.

    test "lists the reflection functions an exception's message/1 opens on a page that calls Exception.message/1" do
      result =
        reach_exception_gate_mfas([reach_reflection_edge({ReachTest.MessageHelper, :fun, 0})])

      assert {ReachTest.Schema, :__changeset__, 0} in result
      refute {ReachTest.Schema, :__schema__, 1} in result
      refute {ReachTest.Error, :message, 1} in result
      refute {ReachTest.MessageHelper, :fun, 0} in result
    end

    test "lists the reflection functions the message/1 of an exception only a message/1's component holds opens" do
      edges = [
        {{ReachTest.MessageHelper, :fun, 0}, {ReachTest.ImplComponent, :template, 0}},
        reach_reflection_edge({ReachTest.Error2, :message, 1})
      ]

      modules = %{
        ReachTest.Error2 =>
          {%{exception?: true, struct?: true}, [{:exception, 1, []}, {:message, 1, []}]},
        ReachTest.ImplComponent =>
          {%{component?: true}, [{:init, 3, [ReachTest.Error2]}, {:template, 0, []}]}
      }

      assert {ReachTest.Schema, :__changeset__, 0} in reach_exception_gate_mfas(edges,
               modules: modules
             )
    end

    # The runtime calls message/1 with an exception of its own, whatever the page's code passes.
    test "opens an exception's message/1 the page also calls with a named module" do
      message_mfa = {ReachTest.Error, :message, 1}

      edges = [
        {{ReachTest.Page, :template, 0}, message_mfa},
        reach_reflection_edge(message_mfa, {:param, 0})
      ]

      opts = [ir_plt: reach_caller_ir_plt(message_mfa)]

      refute {ReachTest.Schema, :__changeset__, 0} in reach_gate_mfas(
               edges,
               [{Exception, :message, 1}],
               reach_exception_opts(opts)
             )

      assert {ReachTest.Schema, :__changeset__, 0} in reach_exception_gate_mfas(edges, opts)
    end

    test "lists no reflection functions only an exception's message/1 opens on a page that doesn't call Exception.message/1" do
      # A function the page doesn't reach calls it.
      edges = [
        {{ReachTest.Unreached, :fun, 0}, {Exception, :message, 1}},
        reach_reflection_edge({ReachTest.Error, :message, 1})
      ]

      refute {ReachTest.Schema, :__changeset__, 0} in reach_gate_mfas(
               edges,
               [{Exception, :message, 1}],
               reach_exception_opts()
             )
    end

    test "lists no reflection functions only an exception's message/1 opens on a page where only a struct's implementation calls Exception.message/1" do
      edges = [
        {{ReachTest.Proto3.TypeA, :fun, 1}, {Exception, :message, 1}},
        reach_reflection_edge({ReachTest.Error, :message, 1})
      ]

      refute {ReachTest.Schema, :__changeset__, 0} in reach_gate_mfas(
               edges,
               [{Exception, :message, 1}, {ReachTest.Proto3, :fun, 1}],
               reach_exception_opts()
             )
    end

    test "lists no reflection functions only the message/1 of an exception the page can't hold opens" do
      edges = [reach_reflection_edge({ReachTest.Error2, :message, 1})]

      modules = %{
        ReachTest.Error2 =>
          {%{exception?: true, struct?: true}, [{:exception, 1, []}, {:message, 1, []}]}
      }

      refute {ReachTest.Schema, :__changeset__, 0} in reach_exception_gate_mfas(edges,
               modules: modules
             )
    end
  end

  describe "list_page_reach/5" do
    setup do
      # The page's client code names TypeA, and its command names TypeB.
      modules =
        Map.update!(reach_modules(), ReachTest.Page, fn {info, functions} ->
          {info, [{:command, 3, [ReachTest.TypeB]} | functions]}
        end)

      call_graph = reach_full(modules)

      [
        graph: CallGraph.get_graph(call_graph),
        module_info_plt: CallGraph.module_info_plt(call_graph)
      ]
    end

    test "lists the MFAs list_page_mfas/5 lists", %{
      graph: graph,
      module_info_plt: module_info_plt
    } do
      reach = list_page_reach(graph, ReachTest.Page, PLT.start(), module_info_plt)

      assert {ReachTest.Page, :template, 0} in reach.mfas
      assert reach.mfas == list_page_mfas(graph, ReachTest.Page, PLT.start(), module_info_plt)
    end

    test "lists the MFAs list_page_mfas/5 lists with a gate" do
      edges = [reach_reflection_edge({ReachTest.ImplHelper, :fun, 0})]
      {call_graph, gate} = reach_gate(edges, [], [])

      reach =
        call_graph
        |> CallGraph.get_graph()
        |> list_page_reach(
          ReachTest.Page,
          PLT.start(),
          CallGraph.module_info_plt(call_graph),
          gate: gate
        )

      assert reach.mfas == list_page_mfas_with_gate(call_graph, ReachTest.Page, gate)
      assert reach.impl_modules == reach_gate_impl_modules(edges, [])
      assert ReachTest.Proto.TypeA in reach.impl_modules
    end

    test "lists the MFAs list_page_impl_mfas/5 lists with seeds", %{
      graph: graph,
      module_info_plt: module_info_plt
    } do
      seeds = page_impl_seeds(graph, module_info_plt)

      reach =
        list_page_reach(graph, ReachTest.Page, PLT.start(), module_info_plt, impl_seeds: seeds)

      assert {ReachTest.Proto.TypeB, :fun, 1} in reach.impl_mfas

      assert reach.impl_mfas ==
               list_page_impl_mfas(graph, ReachTest.Page, PLT.start(), module_info_plt, seeds)
    end

    test "has no implementation MFAs without seeds", %{
      graph: graph,
      module_info_plt: module_info_plt
    } do
      reach = list_page_reach(graph, ReachTest.Page, PLT.start(), module_info_plt)

      refute Map.has_key?(reach, :impl_mfas)
    end

    test "lists no built-in types", %{full_call_graph: full_call_graph} do
      result = list_page_types_with_analysis(full_call_graph, Module17)

      refute Integer in result
      refute List in result
    end

    test "lists no type only the page's server callbacks name", %{
      full_call_graph: full_call_graph
    } do
      result =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module17, :command, 3}, Struct1)
        |> add_edge({Module17, :init, 3}, Module12)
        |> list_page_types_with_analysis(Module17)

      refute Module12 in result
      refute Struct1 in result
    end

    test "lists a type the client code of a server-referenced component names", %{
      full_call_graph: full_call_graph
    } do
      result =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module17, :init, 3}, Module15)
        |> add_edge({Module15, :template, 0}, Module12)
        |> list_page_types_with_analysis(Module17)

      assert Module12 in result
    end

    test "lists a type the page's client code names", %{full_call_graph: full_call_graph} do
      result =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module17, :action, 3}, {Struct1, :__struct__, 1})
        |> add_edge({Module17, :template, 0}, Module12)
        |> list_page_types_with_analysis(Module17)

      assert Module12 in result
      assert Struct1 in result
    end

    test "lists the types sorted", %{full_call_graph: full_call_graph} do
      result =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module17, :template, 0}, Module12)
        |> add_edge({Module17, :template, 0}, Struct1)
        |> list_page_types_with_analysis(Module17)

      assert result == Enum.sort(result)
    end

    test "lists the same types with a gate as without one" do
      {call_graph, gate} = reach_gate([], [], held_types: MapSet.new([ReachTest.TypeB]))
      graph = CallGraph.get_graph(call_graph)
      module_info_plt = CallGraph.module_info_plt(call_graph)

      gated_reach =
        list_page_reach(graph, ReachTest.Page, PLT.start(), module_info_plt, gate: gate)

      ungated_reach = list_page_reach(graph, ReachTest.Page, PLT.start(), module_info_plt)

      assert ReachTest.TypeA in gated_reach.types
      assert gated_reach.types == ungated_reach.types
    end

    test "lists the implementation for a type the page holds and what it reaches" do
      modules = reach_gate_impl_modules([], [])

      assert ReachTest.Proto.TypeA in modules
      assert ReachTest.ImplHelper in modules
    end

    test "lists the implementation of a protocol only the runtime dispatches" do
      refute ReachTest.Proto3.TypeA in reach_gate_impl_modules([], [])
      assert ReachTest.Proto3.TypeA in reach_gate_impl_modules([], [{ReachTest.Proto3, :fun, 1}])
    end

    test "lists the implementation for a held type" do
      refute ReachTest.Proto.TypeB in reach_gate_impl_modules([], [])

      assert ReachTest.Proto.TypeB in reach_gate_impl_modules([], [],
               held_types: MapSet.new([ReachTest.TypeB])
             )
    end

    # A new implementation of that protocol brings no edit the walk of the page's callers finds.
    test "lists a protocol an implementation calls" do
      edges = [{{ReachTest.ImplHelper, :fun, 0}, {ReachTest.Proto3, :fun, 1}}]

      refute ReachTest.Proto3 in reach_gate_impl_modules([], [])
      assert ReachTest.Proto3 in reach_gate_impl_modules(edges, [])
    end

    test "lists the exception whose message the page asks for" do
      edges = [{{ReachTest.Page, :template, 0}, {Exception, :message, 1}}]
      runtime_mfas = [{Exception, :message, 1}]
      opts = reach_exception_opts()

      refute ReachTest.Error in reach_gate_impl_modules([], runtime_mfas, opts)
      assert ReachTest.Error in reach_gate_impl_modules(edges, runtime_mfas, opts)
    end

    test "leaves what the page's own code reaches out of the implementation modules" do
      modules = reach_gate_impl_modules([], [])

      refute ReachTest.Page in modules
      refute ReachTest.Proto in modules
    end

    test "lists no implementation modules with no gate" do
      call_graph = reach_full(reach_modules_with_schema())

      assert call_graph
             |> CallGraph.get_graph()
             |> list_page_reach(
               ReachTest.Page,
               PLT.start(),
               CallGraph.module_info_plt(call_graph)
             )
             |> Map.fetch!(:impl_modules) == MapSet.new()
    end
  end

  describe "list_pattern_makers/1" do
    setup %{full_call_graph: call_graph} do
      %{regex_compiler: compiler_mfas, regex_engine: engine_mfas} =
        list_pattern_makers(call_graph)

      [compiler_mfas: compiler_mfas, engine_mfas: engine_mfas]
    end

    test "gives a function with a regex literal the engine only", %{
      compiler_mfas: compiler_mfas,
      engine_mfas: engine_mfas
    } do
      assert {Module48, :plain_regex, 0} in engine_mfas
      refute {Module48, :plain_regex, 0} in compiler_mfas
    end

    test "gives a function with a regex literal with the E modifier the engine only", %{
      compiler_mfas: compiler_mfas,
      engine_mfas: engine_mfas
    } do
      assert {Module48, :exported_regex_inline, 0} in engine_mfas
      refute {Module48, :exported_regex_inline, 0} in compiler_mfas
    end

    test "gives a function that reads such a regex from a module attribute the engine only", %{
      compiler_mfas: compiler_mfas,
      engine_mfas: engine_mfas
    } do
      assert {Module48, :exported_regex_from_attribute, 0} in engine_mfas
      refute {Module48, :exported_regex_from_attribute, 0} in compiler_mfas
    end

    # The function that compiles the string is the one in Regex, so a page that calls
    # Regex.compile!/1 or interpolates into ~r holds a maker through it.
    test "gives the function Regex.compile!/1 and an interpolated regex compile with both", %{
      compiler_mfas: compiler_mfas,
      engine_mfas: engine_mfas,
      full_call_graph: call_graph
    } do
      assert has_edge?(call_graph, {Module48, :compile_dynamic, 1}, {Regex, :compile!, 1})
      assert has_edge?(call_graph, {Module48, :interpolated_regex, 1}, {Regex, :compile!, 2})

      assert has_edge?(call_graph, {Regex, :compile!, 1}, {Regex, :compile!, 2})
      assert has_edge?(call_graph, {Regex, :compile!, 2}, {Regex, :compile, 2})
      assert has_edge?(call_graph, {Regex, :compile, 2}, {Regex, :do_compile, 2})

      assert {Regex, :do_compile, 2} in compiler_mfas
      assert {Regex, :do_compile, 2} in engine_mfas
    end

    test "gives a function that captures :re.compile/2 both", %{
      compiler_mfas: compiler_mfas,
      engine_mfas: engine_mfas
    } do
      assert {Module48, :capture_compile, 0} in compiler_mfas
      assert {Module48, :capture_compile, 0} in engine_mfas
    end

    test "gives a function that gives :re a pattern as a string both", %{
      compiler_mfas: compiler_mfas,
      engine_mfas: engine_mfas
    } do
      mfas =
        MapSet.new([
          {Module48, :replace_3, 1},
          {Module48, :replace_4, 1},
          {Module48, :run_2, 1},
          {Module48, :run_3, 1},
          {Module48, :split_2, 1},
          {Module48, :split_3, 1}
        ])

      assert MapSet.subset?(mfas, compiler_mfas)
      assert MapSet.subset?(mfas, engine_mfas)
    end

    test "gives every function that needs the compiler the engine too", %{
      compiler_mfas: compiler_mfas,
      engine_mfas: engine_mfas
    } do
      assert MapSet.subset?(compiler_mfas, engine_mfas)
    end

    test "excludes the functions that only run a pattern", %{
      compiler_mfas: compiler_mfas,
      engine_mfas: engine_mfas
    } do
      for mfas <- [compiler_mfas, engine_mfas] do
        refute {Module48, :run_regex, 2} in mfas
        refute {Regex, :do_run, 3} in mfas
        refute {Regex, :maybe_import_pattern, 1} in mfas
        refute {Regex, :safe_run, 3} in mfas
      end
    end

    # Before Elixir 1.20.5 Regex.safe_run/3 calls :re.run/3 itself, and since then it does so through
    # Regex.do_run/3. The edges are added by hand, so both shapes are checked on every version.
    test "excludes the function that calls :re.run/3 in Regex, whatever the Elixir version", %{
      empty_call_graph: call_graph
    } do
      call_graph
      |> add_edge({Regex, :safe_run, 3}, {:re, :run, 3})
      |> add_edge({Regex, :do_run, 3}, {:re, :run, 3})
      |> add_edge({Module48, :run_3, 1}, {:re, :run, 3})

      mfas = MapSet.new([{Module48, :run_3, 1}])

      assert list_pattern_makers(call_graph) == %{regex_compiler: mfas, regex_engine: mfas}
    end

    # In the BEAM file maybe_import_pattern/1 is inlined into names/1, and since Elixir 1.20.5 the call
    # of :re.run/3 is in an anonymous function of do_run/3. The edges are added by hand here too.
    test "excludes what erlc makes of the functions that only run a pattern", %{
      empty_call_graph: call_graph
    } do
      call_graph
      |> add_edge({Regex, :"-do_run/3-fun-0-", 4}, {:re, :import, 1})
      |> add_edge({Regex, :"-do_run/3-fun-0-", 4}, {:re, :run, 3})
      |> add_edge({Regex, :names, 1}, {:re, :import, 1})

      assert list_pattern_makers(call_graph) == %{
               regex_compiler: MapSet.new(),
               regex_engine: MapSet.new()
             }
    end

    test "excludes the functions that only run a pattern in Regex built from its BEAM file" do
      call_graph = start(erlang_info_plt: PLT.start(), beam_elixir_modules: MapSet.new([Regex]))
      build_beam_module(call_graph, Regex, CompiledErlang.info(Regex, @erlang_js_dir), nil)

      %{regex_compiler: compiler_mfas, regex_engine: engine_mfas} =
        list_pattern_makers(call_graph)

      assert {Regex, :do_compile, 2} in compiler_mfas

      running_functions = [do_run: 3, maybe_import_pattern: 1, names: 1, safe_run: 3]

      for mfas <- [compiler_mfas, engine_mfas], mfa <- mfas do
        {Regex, function, arity} = enclosing_function(mfa)
        refute {function, arity} in running_functions
      end
    end

    test "gives an anonymous function of a function that makes a pattern both" do
      call_graph =
        start(erlang_info_plt: PLT.start(), beam_elixir_modules: MapSet.new([Module48]))

      build_beam_module(call_graph, Module48, CompiledErlang.info(Module48, @erlang_js_dir), nil)

      %{regex_compiler: compiler_mfas, regex_engine: engine_mfas} =
        list_pattern_makers(call_graph)

      assert {Module48, :"-run_in_lambda/1-fun-0-", 1} in compiler_mfas
      assert {Module48, :"-run_in_lambda/1-fun-0-", 1} in engine_mfas
    end

    test "excludes the functions of :re", %{
      compiler_mfas: compiler_mfas,
      engine_mfas: engine_mfas,
      full_call_graph: call_graph
    } do
      assert has_edge?(call_graph, {:re, :compile, 1}, {:re, :compile, 2})

      refute Enum.any?(compiler_mfas, &match?({:re, _function, _arity}, &1))
      refute Enum.any?(engine_mfas, &match?({:re, _function, _arity}, &1))
    end

    test "includes none of the runtime's functions in an app with no pages", %{
      bundle_pattern_makers: pattern_makers,
      bundle_runtime_mfas: runtime_mfas
    } do
      # Without it, the runtime would run no regex and the check below would prove nothing.
      assert {Regex, :safe_run, 3} in runtime_mfas

      assert Compiler.list_regex_scripts(runtime_mfas, pattern_makers) == []
    end

    # The graph is built here rather than with Compiler.build_bundle_call_graph!/2, which reads the
    # BEAM-built modules from the application env, shared with the tests that run at the same time.
    test "includes none of the runtime's functions with Regex and String built from BEAM files",
         %{
           ir_plt: ir_plt,
           module_info_plt: module_info_plt
         } do
      beam_elixir_modules = MapSet.new([Regex, String])

      call_graph =
        start(
          beam_elixir_modules: beam_elixir_modules,
          erlang_info_plt: PLT.start(),
          erlang_js_dir: @erlang_js_dir,
          module_info_plt: module_info_plt
        )

      ir_plt
      |> PLT.keys()
      |> Enum.reject(&(&1 in beam_elixir_modules))
      |> TaskUtils.map_concurrently(&build_for_module(call_graph, ir_plt, &1))

      add_non_discoverable_edges(call_graph)

      built_modules =
        Compiler.build_reach!(call_graph, ir_plt, %{
          added_modules: [],
          edited_modules: [],
          removed_modules: []
        })

      assert Regex in built_modules
      assert String in built_modules

      pattern_makers = list_pattern_makers(call_graph)

      runtime_mfas =
        call_graph
        |> clone()
        |> remove_manually_ported_mfas()
        |> list_runtime_mfas()

      # Without it, the runtime would run no regex and the check below would prove nothing.
      assert {Regex, :safe_run, 3} in runtime_mfas

      assert Compiler.list_regex_scripts(runtime_mfas, pattern_makers) == []
    end
  end

  describe "list_runtime_entry_mfas/0" do
    test "returns the MFAs used by the client runtime, pages, components and encoded terms" do
      result = list_runtime_entry_mfas()

      assert {:erlang, :error, 1} in result
      assert {String.Chars, :to_string, 1} in result

      assert {Hologram.Router.Helpers, :page_path, 1} in result

      assert {:re, :import, 1} in result

      # What the model and the entity port reach through a module proxy, which no client-reachable
      # code names for the compiler to follow.
      assert {:erlang, :make_ref, 0} in result
      assert {:re, :run, 3} in result

      # The model builds a declared format from its parsed form, not from its source.
      refute {:re, :compile, 2} in result

      refute {:unicode, :characters_to_binary, 1} in result
      refute {Hologram.Router.Helpers, :asset_path, 1} in result
    end

    # The runtime ships only the Erlang ports the compiler knows are used, and it can't see the
    # calls the hand-written client code makes through the globals.
    test "includes every Erlang function the hand-written client code calls" do
      entry_mfas =
        MapSet.new(list_runtime_entry_mfas(), fn {module, function, arity} ->
          "#{module}.#{function}/#{arity}"
        end)

      calls =
        for {path, js} <- read_client_js_outside_ports(),
            [_call, module, function] <-
              Regex.scan(~r/\bErlang(?:_(\w+))?\["([^"]+\/\d+)"\]/, js) do
          erlang_module = if module == "", do: "erlang", else: String.downcase(module)

          {path, "#{erlang_module}.#{function}"}
        end

      assert {"elixir/io.mjs", "unicode.characters_to_binary/2"} in calls
      assert {"elixir/hologram/db.mjs", "erlang.error/1"} in calls

      # The scheduler calls erlang:apply/2 and erlang:hibernate/3 only for a compiled block that calls
      # them, and that call is an edge of the graph, so the port ships with the block. A hibernate/3
      # called by a name known only at run time reaches the scheduler only when its port is there.
      called_for_blocks = [
        {"erts/scheduler.mjs", "erlang.apply/2"},
        {"erts/scheduler.mjs", "erlang.hibernate/3"}
      ]

      assert called_for_blocks -- calls == []

      assert Enum.reject(calls, fn {_path, mfa} = call ->
               call in called_for_blocks or MapSet.member?(entry_mfas, mfa)
             end) == []
    end
  end

  # esbuild puts an imported module whole into the bundle, with all it imports, so one import of a
  # port module ships every port in it to every app.
  test "no client code outside the Erlang ports imports a port module" do
    importing_paths =
      for {path, js} <- read_client_js_outside_ports(),
          js =~ ~r/(?:\bfrom|\bimport)\s*\(?\s*["'][^"']*\/erlang\/[^"']+["']/ do
        path
      end

    assert importing_paths == []
  end

  describe "list_runtime_mfas/1" do
    # The graph the BUNDLE is derived from, which is the one the compile task feeds this: a
    # manually ported MFA is removed before the runtime set is listed, so its Elixir body - and
    # everything that body reaches - is not what ships. Listing from the full graph instead would
    # measure a build that never happens: a template calling `can?`, for instance, would drag the
    # whole server-side permission subtree (and its Postgrex and calendar types) into a set that
    # in truth carries the JS port.
    setup %{full_call_graph: call_graph} do
      runtime_call_graph =
        call_graph
        |> clone()
        |> remove_manually_ported_mfas()

      [
        runtime_call_graph: runtime_call_graph,
        runtime_mfas: list_runtime_mfas(runtime_call_graph)
      ]
    end

    test "includes MFAs that are reachable by Elixir functions used by the runtime", %{
      runtime_mfas: result
    } do
      assert {Enum, :into, 2} in result
      assert {Enum, :into_protocol, 2} in result
      assert {:lists, :foldl, 3} in result

      assert {Enum, :to_list, 1} in result
      assert {Enum, :reverse, 1} in result
      assert {:lists, :reverse, 1} in result
    end

    # A port or the interpreter raises these by name, so no edge reaches the error modules and the
    # app's own code may never name them.
    test "includes the message functions of the errors raised by name", %{
      runtime_mfas: result
    } do
      assert {Hologram.AccessDeniedError, :message, 1} in result
      assert {Hologram.AssetNotFoundError, :message, 1} in result
      assert {Hologram.WriteBatchTooLargeError, :message, 1} in result
      assert {Hologram.MisuseError, :message, 1} in result
      assert {Hologram.WriteError, :message, 1} in result
    end

    # Only an app that calls IO.inspect/3, sets a group leader, unregisters a name or prints through
    # :io itself pays for it.
    test "excludes the :io function the ports of IO.inspect/3 and IO.warn/2 call", %{
      runtime_mfas: result
    } do
      refute {:erlang, :unregister, 1} in result
      refute {:erts_internal, :group_leader, 2} in result
      refute {:io, :put_chars, 2} in result
    end

    # Only an app whose code reaches a function of IO.ANSI that returns escape codes pays for it.
    test "excludes the port that styles ANSI codes", %{runtime_mfas: result} do
      refute Enum.any?(result, fn {module, _function, _arity} -> module == IO.ANSI end)

      for port <- [
            {:io, :_ansi_style_to_css, 1},
            {:io, :_apply_ansi_codes, 2},
            {:io, :_read_ansi_sequence, 2},
            {:io, :_style_ansi_text, 2}
          ] do
        refute port in result
      end
    end

    # Only an app whose code reaches a function of :io that takes a format pays for it.
    test "excludes the ports that explain format errors", %{runtime_mfas: result} do
      for port <- [
            {:erl_stdlib_errors, :_check_format_string, 1},
            {:erl_stdlib_errors, :_check_io_arguments, 2},
            {:erl_stdlib_errors, :_check_io_format, 3}
          ] do
        refute port in result
      end
    end

    test "excludes MFAs with non-existing modules", %{full_call_graph: call_graph} do
      call_graph_clone = CallGraph.clone(call_graph)

      call_graph_clone
      |> add_edge({Enum, :into, 2}, {Calendar.ISO, :dummy_function_1, 1})
      |> add_edge({Enum, :into, 2}, {NonExistingModuleFixture, :dummy_function_2, 2})
      |> add_edge({Enum, :into, 2}, {:maps, :dummy_function_3, 3})
      |> add_edge({Enum, :into, 2}, {:non_existing_module_fixture, :dummy_function_4, 4})

      result = list_runtime_mfas(call_graph_clone)

      assert {Calendar.ISO, :dummy_function_1, 1} in result
      refute {NonExistingModuleFixture, :dummy_function_2, 2} in result
      assert {:maps, :dummy_function_3, 3} in result
      refute {:non_existing_module_fixture, :dummy_function_4, 4} in result
    end

    test "excludes Hex MFAs", %{full_call_graph: call_graph} do
      call_graph_clone = CallGraph.clone(call_graph)

      call_graph_clone
      |> add_edge({Enum, :into, 2}, {Hex, :start, 2})
      |> add_edge({Enum, :into, 2}, {Hex, :version, 0})

      result = list_runtime_mfas(call_graph_clone)

      assert {Enum, :into, 2} in result

      refute {Hex, :start, 2} in result
      refute {Hex, :version, 0} in result
    end

    test "excludes Hex.* MFAs", %{full_call_graph: call_graph} do
      call_graph_clone = CallGraph.clone(call_graph)

      call_graph_clone
      |> add_edge({Enum, :into, 2}, {Hex.API, :request, 4})
      |> add_edge({Enum, :into, 2}, {Hex.Registry.Server, :versions, 2})

      result = list_runtime_mfas(call_graph_clone)

      assert {Enum, :into, 2} in result

      refute {Hex.API, :request, 4} in result
      refute {Hex.Registry.Server, :versions, 2} in result
    end

    # The positive artifact is a String.Chars implementation rather than an Inspect one: the
    # runtime inspects through the JS port (`Kernel.inspect/1,2` is manually ported), so no
    # Inspect implementation is bundled at all - verified against a built runtime bundle, which
    # carries String.Chars.Integer and no Inspect.Integer. The Inspect refutes stay as the guard
    # for a build where that changes.
    test "excludes Hex implementations for Inspect and String.Chars protocols", %{
      runtime_mfas: result
    } do
      assert {String.Chars.Integer, :__impl__, 1} in result
      assert {String.Chars.Integer, :to_string, 1} in result

      refute {String.Chars.Hex.Solver.PackageRange, :__impl__, 1} in result
      refute {String.Chars.Hex.Solver.PackageRange, :to_string, 1} in result

      refute {Inspect.Hex.Solver.PackageRange, :__impl__, 1} in result
      refute {Inspect.Hex.Solver.PackageRange, :inspect, 2} in result
    end

    test "excludes protocol implementations whose concrete type is not runtime reachable", %{
      runtime_mfas: result
    } do
      refute {StringCharsModule12, :__impl__, 1} in result
      refute {StringCharsModule12, :to_string, 1} in result
    end

    test "includes protocol dispatch helpers used by generic protocol functions", %{
      runtime_mfas: result
    } do
      assert {String.Chars, :to_string, 1} in result
      assert {String.Chars, :impl_for, 1} in result
      assert {String.Chars, :impl_for!, 1} in result
      assert {String.Chars, :struct_impl_for, 1} in result
      assert {Protocol.UndefinedError, :exception, 1} in result
      assert {String.Chars, :__protocol__, 1} in result
    end

    # The graph is built here for the reason given at the pattern makers' test above.
    test "a standard library protocol built from its BEAM file ships its whole dispatcher, in the runtime or in the page",
         %{ir_plt: ir_plt, module_info_plt: module_info_plt} do
      std_lib_modules = Reflection.list_std_lib_elixir_modules()
      protocols = Enum.filter(std_lib_modules, &Reflection.protocol?(&1, module_info_plt))

      call_graph =
        start(
          beam_elixir_modules: MapSet.new(std_lib_modules),
          erlang_info_plt: PLT.start(),
          erlang_js_dir: @erlang_js_dir,
          module_info_plt: module_info_plt
        )

      page_edges =
        for protocol <- protocols, {function, arity} <- protocol.__protocol__(:functions) do
          {{Module14, :template, 0}, {protocol, function, arity}}
        end

      build_for_module(call_graph, ir_plt, Module14)

      call_graph
      |> add_edges(page_edges)
      |> add_non_discoverable_edges()

      Compiler.build_reach!(call_graph, ir_plt, %{
        added_modules: [Module14],
        edited_modules: [],
        removed_modules: []
      })

      remove_manually_ported_mfas(call_graph)
      runtime_mfas = list_runtime_mfas(call_graph)

      page_mfas =
        call_graph
        |> remove_runtime_mfas!(runtime_mfas)
        |> get_graph()
        |> list_page_mfas(Module14, PLT.start(), module_info_plt)

      # The page brings the dispatchers the runtime doesn't have.
      assert {String.Chars, :impl_for!, 1} in runtime_mfas
      assert {List.Chars, :impl_for!, 1} in page_mfas

      shipped_mfas = MapSet.new(runtime_mfas ++ page_mfas)

      for protocol <- protocols, function <- [:__protocol__, :impl_for!, :impl_for] do
        assert {protocol, function, 1} in shipped_mfas
      end
    end

    test "excludes protocol implementations whose type is used only by a page", %{
      full_call_graph: call_graph
    } do
      result =
        call_graph
        |> CallGraph.clone()
        |> add_edge({Module17, :template, 0}, Module12)
        |> list_runtime_mfas()

      refute {StringCharsModule12, :__impl__, 1} in result
      refute {StringCharsModule12, :to_string, 1} in result
    end

    test "excludes protocol implementations whose type is created only in a page's server init",
         %{
           full_call_graph: call_graph
         } do
      result =
        call_graph
        |> CallGraph.clone()
        |> add_edge({Module17, :init, 3}, Module12)
        |> list_runtime_mfas()

      refute {StringCharsModule12, :__impl__, 1} in result
      refute {StringCharsModule12, :to_string, 1} in result
    end

    test "excludes protocol implementations whose type is reachable from broadcast callers", %{
      full_call_graph: call_graph
    } do
      result =
        call_graph
        |> CallGraph.clone()
        |> add_edge({Module13, :my_fun, 0}, {Realtime, :broadcast_action, 3})
        |> add_edge({Module13, :my_fun, 0}, Module12)
        |> list_runtime_mfas()

      refute {StringCharsModule12, :__impl__, 1} in result
      refute {StringCharsModule12, :to_string, 1} in result

      refute {Module13, :my_fun, 0} in result
    end

    test "includes client MFAs of a component referenced only in broadcast caller code", %{
      full_call_graph: call_graph
    } do
      result =
        call_graph
        |> CallGraph.clone()
        |> add_edge({Module13, :my_fun, 0}, {Realtime, :broadcast_action, 3})
        |> add_edge({Module13, :my_fun, 0}, Module38)
        |> list_runtime_mfas()

      assert {Module38, :__props__, 0} in result
      assert {Module38, :__state__, 0} in result
      assert {Module38, :action, 3} in result
      assert {Module38, :init, 2} in result
      assert {Module38, :template, 0} in result

      refute {Module13, :my_fun, 0} in result
    end

    test "includes client MFAs of a component referenced only in code that queues a broadcast", %{
      full_call_graph: call_graph
    } do
      result =
        call_graph
        |> CallGraph.clone()
        |> add_edge({Module38, :command, 3}, {Component, :put_broadcast, 4})
        |> add_edge({Module38, :command, 3}, Module39)
        |> list_runtime_mfas()

      assert {Module39, :__props__, 0} in result
      assert {Module39, :__state__, 0} in result
      assert {Module39, :action, 3} in result
      assert {Module39, :init, 2} in result
      assert {Module39, :template, 0} in result

      refute {Module38, :command, 3} in result
    end

    test "excludes client MFAs of a page module referenced only in broadcast caller code", %{
      full_call_graph: call_graph
    } do
      result =
        call_graph
        |> CallGraph.clone()
        |> add_edge({Module13, :my_fun, 0}, {Realtime, :broadcast_action, 3})
        |> add_edge({Module13, :my_fun, 0}, Module14)
        |> list_runtime_mfas()

      refute {Module14, :action, 3} in result
      refute {Module14, :template, 0} in result
    end

    test "excludes protocol implementations whose type is created in a broadcast-referenced component's server code",
         %{full_call_graph: call_graph} do
      result =
        call_graph
        |> CallGraph.clone()
        |> add_edge({Module13, :my_fun, 0}, {Realtime, :broadcast_action, 3})
        |> add_edge({Module13, :my_fun, 0}, Module38)
        |> add_edge({Module38, :command, 3}, Module12)
        |> list_runtime_mfas()

      refute {StringCharsModule12, :__impl__, 1} in result
      refute {StringCharsModule12, :to_string, 1} in result

      refute {Module38, :command, 3} in result
    end

    test "includes client MFAs of a component referenced in a broadcast-referenced component's own server callbacks",
         %{full_call_graph: call_graph} do
      result =
        call_graph
        |> CallGraph.clone()
        |> add_edge({Module13, :my_fun, 0}, {Realtime, :broadcast_action, 3})
        |> add_edge({Module13, :my_fun, 0}, Module38)
        |> add_edge({Module38, :command, 3}, Module39)
        |> list_runtime_mfas()

      assert {Module39, :__props__, 0} in result
      assert {Module39, :__state__, 0} in result
      assert {Module39, :action, 3} in result
      assert {Module39, :init, 2} in result
      assert {Module39, :template, 0} in result
    end

    test "collects components through a referenced component's client code already at analysis time",
         %{full_call_graph: call_graph} do
      # Module13 broadcasts and references Module38, whose template statically renders
      # Module39, whose own server command creates Module12. The broadcast caller
      # traversal crosses static client code, so Module39 is collected by the analysis
      # itself. Module12's String.Chars implementation does not follow: an implementation
      # for a struct type is in no runtime.
      result =
        call_graph
        |> CallGraph.clone()
        |> add_edge({Module13, :my_fun, 0}, {Realtime, :broadcast_action, 3})
        |> add_edge({Module13, :my_fun, 0}, Module38)
        |> add_edge({Module38, :template, 0}, Module39)
        |> add_edge({Module39, :command, 3}, Module12)
        |> list_runtime_mfas()

      assert {Module39, :template, 0} in result

      refute {StringCharsModule12, :__impl__, 1} in result
      refute {StringCharsModule12, :to_string, 1} in result
    end

    test "treats components reached from a broadcast-chained component's client code as templatables",
         %{full_call_graph: call_graph} do
      # Module13 broadcasts and references Module38, whose server command references
      # Module39 (fixpoint hop), whose template statically renders Module40, whose own
      # server command creates Module12. Module12's String.Chars implementation does not
      # follow: an implementation for a struct type is in no runtime.
      result =
        call_graph
        |> CallGraph.clone()
        |> add_edge({Module13, :my_fun, 0}, {Realtime, :broadcast_action, 3})
        |> add_edge({Module13, :my_fun, 0}, Module38)
        |> add_edge({Module38, :command, 3}, Module39)
        |> add_edge({Module39, :template, 0}, Module40)
        |> add_edge({Module40, :command, 3}, Module12)
        |> list_runtime_mfas()

      assert {Module40, :template, 0} in result

      refute {StringCharsModule12, :__impl__, 1} in result
      refute {StringCharsModule12, :to_string, 1} in result
    end

    # Guards the type-bounded implementation inclusion in both directions: missing
    # built-in type implementations would break rendering of primitives on every page,
    # while any extra entry means implementations of unreachable types (and their
    # dependency subtrees) are getting pulled into the runtime bundle again.
    # The Function implementation is a test fixture (Template.Renderer.Module202).
    test "includes exactly the built-in type implementations of String.Chars", %{
      runtime_mfas: result
    } do
      string_chars_impls =
        result
        |> Enum.map(fn {module, _function, _arity} -> module end)
        |> Enum.uniq()
        |> Enum.filter(&(Reflection.protocol_implementation(&1) == String.Chars))
        |> Enum.sort()

      assert string_chars_impls == [
               String.Chars.Atom,
               String.Chars.BitString,
               String.Chars.Float,
               String.Chars.Function,
               String.Chars.Integer,
               String.Chars.List
             ]
    end

    test "results are deduped", %{runtime_mfas: result} do
      assert result == Enum.uniq(result)
    end

    test "results are sorted", %{runtime_mfas: result} do
      assert result == Enum.sort(result)
    end

    # The analyses PLT is started from the agent, since the walk runs there, and is linked to it
    # while it runs, so a PLT left running would stay among the agent's links.
    test "stops the analyses PLT it starts", %{full_call_graph: call_graph} do
      {:links, links_before} = Process.info(call_graph.pid, :links)

      list_runtime_mfas(call_graph)

      {:links, links_after} = Process.info(call_graph.pid, :links)

      assert MapSet.new(links_after) == MapSet.new(links_before)
    end

    test "does not copy the graph out of the agent", %{
      runtime_call_graph: call_graph,
      runtime_mfas: runtime_mfas
    } do
      walked_mfas =
        call_without_copying_graph(fn ->
          list_runtime_mfas(call_graph)
        end)

      assert walked_mfas == runtime_mfas
    end
  end

  describe "list_struct_dependents/4" do
    test "returns the modules with an edge to an entity type or to its struct functions", %{
      empty_call_graph: call_graph
    } do
      build(call_graph, IR.for_module(Module9))
      build(call_graph, IR.for_module(Module10))
      build(call_graph, IR.for_module(Module11))

      add_edges(call_graph, [
        {{Module9, :my_fun_1, 0}, ReadersReport},
        {{Module10, :fun_1, 0}, {ReadersReport, :__struct__, 1}},
        {{Module11, :fun_1, 0}, {ReadersReport, :fun_1, 1}}
      ])

      assert list_struct_dependents(call_graph, PLT.start(), [ReadersReport], [ReadersReport]) ==
               %{
                 callers: Enum.sort([Module9, Module10]),
                 inspect_impls: []
               }
    end

    test "leaves out a module whose IR names an entity type and holds no struct of it", %{
      empty_call_graph: call_graph
    } do
      type_ir = %IR.AtomType{value: ReadersReport}
      struct_key_ir = %IR.AtomType{value: :__struct__}

      map_ir = %IR.MapType{data: [{struct_key_ir, type_ir}]}

      other_struct_ir = %IR.MapType{
        data: [
          {struct_key_ir, %IR.AtomType{value: Struct1}},
          {%IR.AtomType{value: :a}, type_ir}
        ]
      }

      clause_ir = %IR.FunctionClause{
        params: [map_ir],
        guards: [],
        body: %IR.Block{expressions: []}
      }

      ir_plt =
        PLT.start()
        |> PLT.put(Module9, [type_ir, other_struct_ir])
        |> PLT.put(Module10, [type_ir, %IR.ListType{data: [map_ir]}])
        |> PLT.put(Module11, clause_ir)

      for module <- [Module9, Module10, Module11] do
        build(call_graph, IR.for_module(module))
        add_edge(call_graph, {module, :fun_1, 0}, ReadersReport)
      end

      assert list_struct_dependents(call_graph, ir_plt, [ReadersReport], [ReadersReport]).callers ==
               Enum.sort([Module10, Module11])
    end

    test "returns a module whose IR calls an entity type's __struct__/1 and whose only edge is to the type",
         %{empty_call_graph: call_graph} do
      call_ir = fn type ->
        %IR.RemoteFunctionCall{
          module: %IR.AtomType{value: type},
          function: :__struct__,
          args: [%IR.ListType{data: []}]
        }
      end

      ir_plt =
        PLT.start()
        |> PLT.put(Module9, call_ir.(ReadersReport))
        |> PLT.put(Module10, call_ir.(Struct1))

      for module <- [Module9, Module10] do
        build(call_graph, IR.for_module(module))
        add_edge(call_graph, {module, :fun_1, 0}, ReadersReport)
      end

      assert list_struct_dependents(call_graph, ir_plt, [ReadersReport], [ReadersReport]).callers ==
               [Module9]
    end

    test "returns the Inspect implementation of an entity type", %{empty_call_graph: call_graph} do
      impl = Module.safe_concat(Inspect, InspectedEntity)
      build(call_graph, IR.for_module(impl))

      assert list_struct_dependents(call_graph, PLT.start(), [InspectedEntity], [InspectedEntity]) ==
               %{
                 callers: [],
                 inspect_impls: [impl]
               }
    end

    test "leaves out the changed modules", %{empty_call_graph: call_graph} do
      build(call_graph, IR.for_module(Module9))
      add_edge(call_graph, {Module9, :my_fun_1, 0}, ReadersReport)

      assert list_struct_dependents(call_graph, PLT.start(), [ReadersReport], [
               ReadersReport,
               Module9
             ]).callers == []
    end

    test "leaves out the modules the graph does not hold", %{empty_call_graph: call_graph} do
      add_edge(call_graph, {Module11, :fun_1, 0}, ReadersReport)

      assert list_struct_dependents(call_graph, PLT.start(), [ReadersReport], [ReadersReport]).callers ==
               []
    end

    test "leaves out the removed modules", %{empty_call_graph: call_graph} do
      removed_ir = %{IR.for_module(Module10) | module: %IR.AtomType{value: :removed_module}}

      build(call_graph, removed_ir)
      add_edge(call_graph, {:removed_module, :fun_1, 0}, ReadersReport)

      assert list_struct_dependents(call_graph, PLT.start(), [ReadersReport], [ReadersReport]).callers ==
               []
    end

    test "returns no module for no entity type", %{
      empty_call_graph: call_graph
    } do
      build(call_graph, IR.for_module(Module9))
      add_edge(call_graph, {Module9, :my_fun_1, 0}, {Struct1, :__struct__, 1})

      assert list_struct_dependents(call_graph, PLT.start(), [], [Struct1]) == %{
               callers: [],
               inspect_impls: []
             }
    end
  end

  describe "load/2" do
    setup do
      dump_dir = Path.join([@tmp_dir, "tests", "compiler", "call_graph", "load_2"])
      clean_dir(dump_dir)

      [dump_path: Path.join(dump_dir, Reflection.call_graph_dump_file_name())]
    end

    test "loads the graph and the modules of a dump of this version", %{
      dump_path: dump_path,
      empty_call_graph: call_graph
    } do
      call_graph
      |> add_edge(:vertex_1, :vertex_2)
      |> build(IR.for_module(Module9))
      |> dump(dump_path)

      call_graph_2 = start()

      assert load(call_graph_2, dump_path) == :ok
      assert get_graph(call_graph_2) == get_graph(call_graph)
      assert modules(call_graph_2) == MapSet.new([Module9])
    end

    test "loads the entries of the Erlang info PLT with the graph", %{dump_path: dump_path} do
      info = erlang_info(%{{:run, 0} => [{:lists, :reverse, 1}]})
      dumped_plt = PLT.put(PLT.start(), :my_module, info)

      [erlang_info_plt: dumped_plt]
      |> start()
      |> build_beam_module(:my_module, info, nil)
      |> dump(dump_path)

      erlang_info_plt = PLT.start()
      call_graph = start(erlang_info_plt: erlang_info_plt)

      assert load(call_graph, dump_path) == :ok
      assert PLT.get_all(erlang_info_plt) == %{my_module: info}
      assert has_edge?(call_graph, {:my_module, :run, 0}, {:lists, :reverse, 1})

      state = Agent.get(call_graph.pid, & &1)
      refute Map.has_key?(state, :erlang_infos)
      refute Map.has_key?(state, :beam_elixir_modules)
      refute Map.has_key?(state, :pausable_execution?)
    end

    test "loads a dump with the same BEAM-built Elixir modules", %{dump_path: dump_path} do
      opts = [erlang_info_plt: PLT.start(), beam_elixir_modules: MapSet.new([Module45])]

      opts
      |> start()
      |> add_edge(:vertex_1, :vertex_2)
      |> dump(dump_path)

      call_graph = start(opts)

      assert load(call_graph, dump_path) == :ok
      assert has_edge?(call_graph, :vertex_1, :vertex_2)
    end

    test "loads a dump with every Elixir module BEAM-built", %{dump_path: dump_path} do
      opts = [erlang_info_plt: PLT.start(), beam_elixir_modules: :all]

      opts
      |> start()
      |> add_edge(:vertex_1, :vertex_2)
      |> dump(dump_path)

      call_graph = start(opts)

      assert load(call_graph, dump_path) == :ok
      assert has_edge?(call_graph, :vertex_1, :vertex_2)
    end

    test "does not load a dump made with a set when every Elixir module is BEAM-built", %{
      dump_path: dump_path
    } do
      [erlang_info_plt: PLT.start(), beam_elixir_modules: MapSet.new([Module45])]
      |> start()
      |> add_edge(:vertex_1, :vertex_2)
      |> dump(dump_path)

      call_graph = start(erlang_info_plt: PLT.start(), beam_elixir_modules: :all)

      assert load(call_graph, dump_path) == :error
      assert get_graph(call_graph) == Digraph.new()
    end

    test "does not load a dump with pausable execution set the other way", %{
      dump_path: dump_path,
      empty_call_graph: call_graph
    } do
      call_graph
      |> add_edge(:vertex_1, :vertex_2)
      |> dump(dump_path)

      pausable_call_graph = %{start() | pausable_execution?: true}

      assert load(pausable_call_graph, dump_path) == :error
      assert edges(pausable_call_graph) == []

      dump(pausable_call_graph, dump_path)

      assert load(start(), dump_path) == :error
      assert load(pausable_call_graph, dump_path) == :ok
    end

    test "does not load a dump with other BEAM-built Elixir modules", %{dump_path: dump_path} do
      info = erlang_info(%{{:run, 0} => []})
      dumped_plt = PLT.put(PLT.start(), :my_module, info)

      [erlang_info_plt: dumped_plt, beam_elixir_modules: MapSet.new([Module45])]
      |> start()
      |> add_edge(:vertex_1, :vertex_2)
      |> dump(dump_path)

      erlang_info_plt = PLT.start()
      call_graph = start(erlang_info_plt: erlang_info_plt)

      assert load(call_graph, dump_path) == :error
      assert get_graph(call_graph) == Digraph.new()
      assert PLT.get_all(erlang_info_plt) == %{}
    end

    test "does not load a dump with no BEAM-built Elixir modules written", %{dump_path: dump_path} do
      state = %{
        erlang_infos: %{},
        graph: Digraph.new(),
        modules: MapSet.new(),
        pausable_execution?: false,
        reach: nil
      }

      File.write!(dump_path, SerializationUtils.serialize({12, state}))

      assert load(start(), dump_path) == :error
    end

    test "loads the graph alone into a call graph with no Erlang info PLT", %{
      dump_path: dump_path
    } do
      erlang_info_plt = PLT.put(PLT.start(), :my_module, erlang_info(%{}))

      [erlang_info_plt: erlang_info_plt]
      |> start()
      |> add_edge(:vertex_1, :vertex_2)
      |> dump(dump_path)

      call_graph = start()

      assert load(call_graph, dump_path) == :ok
      assert has_edge?(call_graph, :vertex_1, :vertex_2)
    end

    test "does not load a dump of another version", %{dump_path: dump_path} do
      graph = Digraph.add_edge(Digraph.new(), :vertex_1, :vertex_2)
      state = %{graph: graph, modules: MapSet.new([Module9])}
      File.write!(dump_path, SerializationUtils.serialize({0, state}))

      call_graph = start()

      assert load(call_graph, dump_path) == :error
      assert get_graph(call_graph) == Digraph.new()
      assert modules(call_graph) == MapSet.new()
    end

    test "does not load a dump written before the dump version existed", %{dump_path: dump_path} do
      graph = Digraph.add_edge(Digraph.new(), :vertex_1, :vertex_2)
      File.write!(dump_path, SerializationUtils.serialize(graph))

      call_graph = start()

      assert load(call_graph, dump_path) == :error
      assert get_graph(call_graph) == Digraph.new()
    end
  end

  # Registering an MFA here takes the transpiled original OUT of every bundle, and the client
  # runtime is where the replacement is put in - by hand, in ported_functions.mjs or, for the data
  # layer's modules, in data_layer.mjs. Miss that half and the function is simply gone: the
  # browser answers a call to it with UndefinedFunctionError, which no Elixir test and no
  # JavaScript test of the port itself can see, because both call the port directly rather than
  # through the interpreter's registry.
  #
  # Matched over ANY whitespace between the two arguments rather than over the newline and indent
  # the formatter happens to write: a Windows checkout reads that file with CRLF, and a run there
  # found every one of them missing.
  test "every manually ported Elixir MFA is defined in the client runtime" do
    runtime_js = Enum.map_join(@runtime_js_paths, "\n", &File.read!/1)

    unregistered =
      Enum.reject(manually_ported_elixir_mfas(), fn {module, function, arity} ->
        module_name = Regex.escape(Reflection.module_name(module))
        function_name = Regex.escape("#{function}/#{arity}")

        registration = ~r/"#{module_name}",\s*"#{function_name}",/

        Regex.match?(registration, runtime_js)
      end)

    assert unregistered == []
  end

  test "every module the data layer defines ports for is a ported module of its subsystem, and the reverse" do
    subsystem = Keyword.fetch!(Compiler.optional_runtime_subsystems(), :data_layer)

    data_layer_js =
      [Reflection.root_dir(), "assets", "js", subsystem.file]
      |> Path.join()
      |> File.read!()

    defined_module_names =
      ~r/defineManuallyPortedFunction\(\s*"([^"]+)"/
      |> Regex.scan(data_layer_js, capture: :all_but_first)
      |> List.flatten()
      |> Enum.uniq()
      |> Enum.sort()

    ported_module_names =
      subsystem.ported_modules
      |> Enum.map(&Reflection.module_name/1)
      |> Enum.sort()

    assert defined_module_names == ported_module_names
  end

  test "async_ported_erlang_mfas/0" do
    result = async_ported_erlang_mfas()

    assert {:binary, :replace, 4} in result
    assert {:lists, :foldr, 3} in result
    assert {:lists, :map, 2} in result
  end

  test "manually_ported_elixir_mfas/0" do
    result = manually_ported_elixir_mfas()

    assert is_list(result)
    assert {Kernel, :inspect, 1} in result
    assert {String, :trim, 1} in result

    assert {FunctionClauseError, :blame, 2} in result

    assert {Hologram.Auth, :has_role?, 2} in result
    assert {Hologram.Auth, :has_role?, 3} in result

    assert {Hologram.Entity, :new, 1} in result
    assert {Hologram.Entity, :new, 2} in result
    assert {Hologram.Entity, :validate, 1} in result
    assert {Hologram.Entity, :validate, 2} in result

    assert {Hologram.Job, :cancel, 1} in result
    assert {Hologram.Job, :cancel, 2} in result
  end

  test "module_vertices/2", %{empty_call_graph: call_graph} do
    ir = IR.for_module(Module13)

    call_graph
    |> add_vertex({:module_1, :fun_a, 1})
    |> add_vertex({:module_3, :fun_b, 2})
    |> build(ir)
    |> add_vertex(:module_4)

    assert module_vertices(call_graph, Module13) == [
             {Module13, :fun_b, 2},
             {Module13, :fun_d, 4},
             {Module13, :fun_e, 2}
           ]
  end

  test "module_vertices/2 includes the dynamic calls of the module's functions", %{
    empty_call_graph: call_graph
  } do
    build(call_graph, IR.for_module(Module42))

    result =
      call_graph
      |> module_vertices(Module42)
      |> Enum.sort()

    assert result == [
             {Module42, :my_fun, 1},
             {:dynamic_call, {Module42, :my_fun, 1}, :__changeset__, 0, {:param, 0}}
           ]
  end

  test "module_vertices/2 includes the indirect calls of the module's functions", %{
    empty_call_graph: call_graph
  } do
    build(call_graph, IR.for_module(Module49))

    indirect_call = {:indirect_call, {Module49, :my_fun_1, 2}, {nil, :build, 1}, [{:param, 1}]}

    assert indirect_call in module_vertices(call_graph, Module49)
  end

  test "module_info_plt/1" do
    module_info_plt = PLT.start()

    assert module_info_plt(start(module_info_plt: module_info_plt)) == module_info_plt
    assert module_info_plt(start()) == nil
  end

  describe "modules/1" do
    test "empty at first", %{empty_call_graph: call_graph} do
      assert modules(call_graph) == MapSet.new()
    end

    test "lists the modules whose definitions were built", %{empty_call_graph: call_graph} do
      call_graph
      |> build(IR.for_module(Module9))
      |> build(IR.for_module(Module10))

      assert modules(call_graph) == MapSet.new([Module9, Module10])
    end

    test "leaves out a module only named by a call", %{empty_call_graph: call_graph} do
      build(call_graph, IR.for_module(Module14))

      assert has_vertex?(call_graph, {Module16, :my_fun_16a, 2})
      refute Module16 in modules(call_graph)
    end
  end

  describe "narrow_diff/2" do
    setup do
      module_info_plt =
        PLT.start()
        |> PLT.put(NarrowDiff.Page, %{page?: true})
        |> PLT.put(NarrowDiff.Caller, %{broadcast_caller?: true})
        |> PLT.put(NarrowDiff.HeldImpl, %{
          protocol_implementation?: true,
          implemented_protocol: NarrowDiff.HeldProtocol
        })
        |> PLT.put(NarrowDiff.OtherImpl, %{
          protocol_implementation?: true,
          implemented_protocol: NarrowDiff.OtherProtocol
        })
        |> PLT.put(NarrowDiff.Held, %{})
        |> PLT.put(NarrowDiff.Other, %{})

      call_graph =
        start(
          modules: MapSet.new([NarrowDiff.Held, NarrowDiff.HeldProtocol]),
          module_info_plt: module_info_plt
        )

      [call_graph: call_graph, module_info_plt: module_info_plt]
    end

    test "keeps every removed module", %{call_graph: call_graph} do
      diff = narrow_diff_fixture([], [], [NarrowDiff.Held, NarrowDiff.Other])

      assert narrow_diff(call_graph, diff) == diff
    end

    test "keeps an edited module the graph holds", %{call_graph: call_graph} do
      diff = narrow_diff_fixture([], [NarrowDiff.Held], [])

      assert narrow_diff(call_graph, diff) == diff
    end

    test "drops an edited module the graph does not hold", %{call_graph: call_graph} do
      diff = narrow_diff_fixture([], [NarrowDiff.Other], [])

      assert narrow_diff(call_graph, diff) == narrow_diff_fixture([], [], [])
    end

    test "drops an added module outside the reach", %{call_graph: call_graph} do
      diff = narrow_diff_fixture([NarrowDiff.Other], [], [])

      assert narrow_diff(call_graph, diff) == narrow_diff_fixture([], [], [])
    end

    test "keeps an added or edited page", %{call_graph: call_graph} do
      diff = narrow_diff_fixture([NarrowDiff.Page], [NarrowDiff.Page], [])

      assert narrow_diff(call_graph, diff) == diff
    end

    test "keeps an added or edited broadcast caller", %{call_graph: call_graph} do
      diff = narrow_diff_fixture([NarrowDiff.Caller], [NarrowDiff.Caller], [])

      assert narrow_diff(call_graph, diff) == diff
    end

    test "keeps an added or edited implementation of a protocol the graph holds", %{
      call_graph: call_graph
    } do
      diff = narrow_diff_fixture([NarrowDiff.HeldImpl], [NarrowDiff.HeldImpl], [])

      assert narrow_diff(call_graph, diff) == diff
    end

    test "drops an implementation of a protocol the graph does not hold", %{
      call_graph: call_graph
    } do
      diff = narrow_diff_fixture([NarrowDiff.OtherImpl], [NarrowDiff.OtherImpl], [])

      assert narrow_diff(call_graph, diff) == narrow_diff_fixture([], [], [])
    end

    test "keeps an added module a function of the graph calls", %{call_graph: call_graph} do
      add_edge(call_graph, {NarrowDiff.Held, :fun, 0}, {NarrowDiff.Other, :fun, 0})
      diff = narrow_diff_fixture([NarrowDiff.Other], [], [])

      assert narrow_diff(call_graph, diff) == diff
    end

    test "drops an added module the graph names only as a value", %{call_graph: call_graph} do
      add_edge(call_graph, {NarrowDiff.Held, :fun, 0}, NarrowDiff.Other)
      diff = narrow_diff_fixture([NarrowDiff.Other], [], [])

      assert narrow_diff(call_graph, diff) == narrow_diff_fixture([], [], [])
    end

    test "keeps an added component the graph names as a value", %{call_graph: call_graph} do
      PLT.put(call_graph.module_info_plt, NarrowDiff.Component, %{component?: true})
      add_edge(call_graph, {NarrowDiff.Held, :fun, 0}, NarrowDiff.Component)
      diff = narrow_diff_fixture([NarrowDiff.Component], [], [])

      assert narrow_diff(call_graph, diff) == diff
    end

    test "keeps an added module with OTP callbacks the graph names as a value, only with pausable execution on",
         %{call_graph: call_graph} do
      PLT.put(call_graph.module_info_plt, NarrowDiff.Server, %{otp_callbacks: [init: 1]})
      add_edge(call_graph, {NarrowDiff.Held, :fun, 0}, NarrowDiff.Server)
      diff = narrow_diff_fixture([NarrowDiff.Server], [], [])

      assert narrow_diff(%{call_graph | pausable_execution?: true}, diff) == diff

      assert narrow_diff(%{call_graph | pausable_execution?: false}, diff) ==
               narrow_diff_fixture([], [], [])
    end

    test "keeps an edited module the graph does not hold whose OTP vertex was reached and that now has child_spec/1",
         %{module_info_plt: module_info_plt} do
      PLT.put(module_info_plt, NarrowDiff.Child, %{child_spec?: true})
      PLT.put(module_info_plt, NarrowDiff.Other, %{child_spec?: false})

      reached_vertices =
        MapSet.new([otp_vertex(NarrowDiff.Child), otp_vertex(NarrowDiff.Other)])

      call_graph =
        start(
          module_info_plt: module_info_plt,
          reach: %{
            pending_impl_candidates: [],
            reached_vertices: reached_vertices,
            server_vertices: MapSet.new(),
            templatables: MapSet.new(),
            types: MapSet.new()
          }
        )

      diff = narrow_diff_fixture([], [NarrowDiff.Child, NarrowDiff.Other], [])

      assert narrow_diff(%{call_graph | pausable_execution?: true}, diff) ==
               narrow_diff_fixture([], [NarrowDiff.Child], [])
    end

    test "keeps an edited module the graph does not hold that only server code named and that is now a component",
         %{module_info_plt: module_info_plt} do
      PLT.put(module_info_plt, NarrowDiff.Component, %{component?: true})
      PLT.put(module_info_plt, NarrowDiff.Server, %{otp_callbacks: [init: 1]})

      call_graph =
        narrow_diff_server_call_graph(module_info_plt, [
          NarrowDiff.Component,
          NarrowDiff.Other,
          NarrowDiff.Server,
          otp_vertex(NarrowDiff.Server)
        ])

      diff =
        narrow_diff_fixture(
          [],
          [NarrowDiff.Component, NarrowDiff.Other, NarrowDiff.Server],
          []
        )

      assert narrow_diff(%{call_graph | pausable_execution?: true}, diff) ==
               narrow_diff_fixture([], [NarrowDiff.Component], [])
    end

    test "keeps an edited module the graph does not hold whose function server code calls and is no protocol's any more",
         %{module_info_plt: module_info_plt} do
      PLT.put(module_info_plt, NarrowDiff.OtherProtocol, %{
        protocol?: true,
        protocol_functions: [fun: 1]
      })

      call_graph =
        narrow_diff_server_call_graph(module_info_plt, [
          {NarrowDiff.Other, :fun, 1},
          {NarrowDiff.OtherProtocol, :fun, 1}
        ])

      diff = narrow_diff_fixture([], [NarrowDiff.Other, NarrowDiff.OtherProtocol], [])

      assert narrow_diff(call_graph, diff) ==
               narrow_diff_fixture([], [NarrowDiff.Other], [])
    end

    test "keeps an added struct nothing names", %{call_graph: call_graph} do
      PLT.put(call_graph.module_info_plt, NarrowDiff.Struct, %{struct?: true})
      diff = narrow_diff_fixture([NarrowDiff.Struct], [], [])

      assert narrow_diff(call_graph, diff) == diff
    end

    test "keeps an edited module the graph does not hold that is now a struct", %{
      call_graph: call_graph
    } do
      PLT.put(call_graph.module_info_plt, NarrowDiff.Struct, %{struct?: true})
      diff = narrow_diff_fixture([], [NarrowDiff.Struct], [])

      assert narrow_diff(call_graph, diff) == diff
    end

    test "keeps the order of the given lists", %{call_graph: call_graph} do
      diff =
        narrow_diff_fixture(
          [NarrowDiff.Page, NarrowDiff.Other, NarrowDiff.Caller],
          [NarrowDiff.HeldImpl, NarrowDiff.Other, NarrowDiff.Held],
          []
        )

      assert narrow_diff(call_graph, diff) ==
               narrow_diff_fixture(
                 [NarrowDiff.Page, NarrowDiff.Caller],
                 [NarrowDiff.HeldImpl, NarrowDiff.Held],
                 []
               )
    end
  end

  describe "protocol_metadata_mfa?/2" do
    test "a protocol's dispatch function" do
      assert protocol_metadata_mfa?({Protocol1, :impl_for!, 1}, module_info_plt_fixture())
    end

    test "an implementation's __impl__/1" do
      impl = Module.safe_concat(Protocol1, Struct1)

      assert protocol_metadata_mfa?({impl, :__impl__, 1}, module_info_plt_fixture())
    end

    test "a protocol's own function" do
      refute protocol_metadata_mfa?({Protocol1, :my_fun, 1}, module_info_plt_fixture())
    end

    test "a function of that name in a module that is no protocol" do
      refute protocol_metadata_mfa?({Module5, :impl_for, 1}, module_info_plt_fixture())
    end

    test "no vertex" do
      refute protocol_metadata_mfa?(nil, module_info_plt_fixture())
    end
  end

  test "option_by_name_vertex/1" do
    assert option_by_name_vertex(:pretty_print) == {:"$option_by_name", :pretty_print, 0}
  end

  test "option_vertex/1" do
    assert option_vertex(:pretty_print) == {:"$option", :pretty_print, 0}
  end

  describe "option_vertex?/1" do
    test "option vertex" do
      assert option_vertex?(option_vertex(:pretty_print))
    end

    test "by-name vertex" do
      assert option_vertex?(option_by_name_vertex(:pretty_print))
    end

    test "other vertices" do
      refute option_vertex?({:my_module, :pretty_print, 0})
      refute option_vertex?(MyModule)
      refute option_vertex?({:dynamic_call, {MyModule, :f, 0}, :g, 1, {:param, 0}})
    end
  end

  test "otp_vertex/1" do
    assert otp_vertex(MyModule) == {MyModule, :"$otp", 0}
  end

  describe "otp_vertex?/1" do
    test "OTP vertex" do
      assert otp_vertex?(otp_vertex(MyModule))
    end

    test "function" do
      refute otp_vertex?({MyModule, :otp, 0})
    end

    test "module" do
      refute otp_vertex?(MyModule)
    end
  end

  describe "page_impl_seeds/2" do
    test "lists the struct types broadcast callers' code names" do
      modules =
        Map.put(reach_modules(), ReachTest.CallerHelper, {%{}, [{:fun, 0, [ReachTest.TypeB]}]})

      call_graph = reach_full(modules)
      module_info_plt = CallGraph.module_info_plt(call_graph)

      seeds = page_impl_seeds(CallGraph.get_graph(call_graph), module_info_plt)

      assert ReachTest.TypeB in seeds.types
    end

    test "lists the struct types the runtime's code names" do
      modules = Map.put(reach_modules(), Exception, {%{}, [{:message, 1, [ReachTest.TypeB]}]})

      call_graph = reach_full(modules)
      module_info_plt = CallGraph.module_info_plt(call_graph)

      seeds = page_impl_seeds(CallGraph.get_graph(call_graph), module_info_plt)

      assert ReachTest.TypeB in seeds.types
    end

    test "leaves out a type only a manually ported function's Elixir body names" do
      modules =
        Map.merge(reach_modules(), %{
          Kernel => {%{}, [{:inspect, 1, [ReachTest.TypeB]}]},
          ReachTest.CallerHelper => {%{}, [{:fun, 0, [{Kernel, :inspect, 1}]}]}
        })

      call_graph = reach_full(modules)
      module_info_plt = CallGraph.module_info_plt(call_graph)

      seeds = page_impl_seeds(CallGraph.get_graph(call_graph), module_info_plt)

      refute ReachTest.TypeB in seeds.types
    end

    test "lists the protocol functions the runtime's entries reach" do
      graph = Digraph.add_edge(Digraph.new(), {Exception, :message, 1}, {Protocol1, :my_fun, 1})

      seeds = page_impl_seeds(graph, module_info_plt_fixture())

      assert seeds.runtime_protocol_vertices == [{Protocol1, :my_fun, 1}]
    end

    test "leaves out a protocol only a manually ported function's Elixir body calls" do
      graph =
        Digraph.new()
        |> Digraph.add_edge({Exception, :message, 1}, {Kernel, :inspect, 1})
        |> Digraph.add_edge({Kernel, :inspect, 1}, {Protocol1, :my_fun, 1})

      seeds = page_impl_seeds(graph, module_info_plt_fixture())

      assert seeds.runtime_protocol_vertices == []
    end
  end

  describe "patch/3" do
    test "adds modules", %{empty_call_graph: call_graph_1} do
      module_9_ir = IR.for_module(Module9)
      module_10_ir = IR.for_module(Module10)

      ir_plt =
        PLT.start()
        |> PLT.put(Module9, module_9_ir)
        |> PLT.put(Module10, module_10_ir)

      call_graph_2 =
        start()
        |> build(module_9_ir)
        |> build(module_10_ir)

      diff = %{
        added_modules: [Module10, Module9],
        removed_modules: [],
        edited_modules: []
      }

      patch(call_graph_1, ir_plt, diff)

      assert get_graph(call_graph_1) == get_graph(call_graph_2)
    end

    test "rebuilds the callback call edge of an edited module", %{empty_call_graph: call_graph} do
      callback_call =
        fun_def_ir(%IR.AnonymousFunctionCall{
          function: %IR.Variable{name: :x, version: 0},
          args: []
        })

      plain = fun_def_ir(%IR.AtomType{value: :ok})

      module_ir = fn fun_def ->
        %IR.ModuleDefinition{
          module: %IR.AtomType{value: Module1},
          body: %IR.Block{expressions: [fun_def]}
        }
      end

      diff = %{added_modules: [], removed_modules: [], edited_modules: [Module1]}

      build(call_graph, module_ir.(callback_call))
      assert has_edge?(call_graph, {Module1, :my_fun, 1}, callback_call_vertex())

      patch(call_graph, PLT.put(PLT.start(), Module1, module_ir.(plain)), diff)
      refute has_edge?(call_graph, {Module1, :my_fun, 1}, callback_call_vertex())

      patch(call_graph, PLT.put(PLT.start(), Module1, module_ir.(callback_call)), diff)
      assert has_edge?(call_graph, {Module1, :my_fun, 1}, callback_call_vertex())
    end

    test "keeps a gated call when either of its modules is edited" do
      modules = reach_modules_with_format([@heavy_format])

      expected_graph =
        modules
        |> reach_full()
        |> get_graph()

      for module <- [:io_lib_format, :io_lib_pretty] do
        call_graph = reach_full(modules)
        info = reach_erlang_info(modules, module)
        patch_erlang_modules(call_graph, PLT.start(), %{module => info})

        assert get_graph(call_graph) == expected_graph
      end
    end

    test "removes the gated calls of a removed module" do
      modules = reach_modules_with_format([])
      call_graph = reach_full(modules)
      patch(call_graph, PLT.start(), narrow_diff_fixture([], [], [:io_lib_format]))

      gated_call? = &match?({:gated_call, _from, _option_vertex, _to}, &1)

      refute call_graph
             |> vertices()
             |> Enum.any?(gated_call?)
    end

    test "rebuilds the edge to an option vertex of an edited module", %{module_info_plt: plt} do
      module_ir = fn format ->
        %IR.ModuleDefinition{
          module: %IR.AtomType{value: Module1},
          body: %IR.Block{expressions: [fun_def_ir(format_call_ir(format))]}
        }
      end

      full_build = fn format ->
        [module_info_plt: plt]
        |> start()
        |> add_non_discoverable_edges()
        |> build(module_ir.(format))
      end

      light = %IR.StringType{value: "~s"}
      heavy = %IR.StringType{value: "~p"}

      light_graph = get_graph(full_build.(light))
      heavy_graph = get_graph(full_build.(heavy))

      edge = {{Module1, :my_fun, 1}, option_vertex(:pretty_print)}
      refute edge in Digraph.edges(light_graph)
      assert edge in Digraph.edges(heavy_graph)

      call_graph = full_build.(light)
      diff = %{added_modules: [], removed_modules: [], edited_modules: [Module1]}

      patch(call_graph, PLT.put(PLT.start(), Module1, module_ir.(heavy)), diff)
      assert get_graph(call_graph) == heavy_graph

      patch(call_graph, PLT.put(PLT.start(), Module1, module_ir.(light)), diff)
      assert get_graph(call_graph) == light_graph
    end

    test "removes modules", %{empty_call_graph: call_graph} do
      call_graph
      |> add_edge({:module_1, :fun_a, :arity_a}, {:module_2, :fun_b, :arity_b})
      |> add_edge({:module_2, :fun_c, :arity_c}, {:module_3, :fun_d, :arity_d})
      |> add_edge({:module_1, :fun_e, :arity_e}, {:module_3, :fun_f, :arity_f})
      |> add_edge({:module_4, :fun_g, :arity_g}, :module_2)
      |> add_edge({:module_5, :fun_h, :arity_h}, :module_6)

      ir_plt = PLT.start()

      diff = %{
        added_modules: [],
        removed_modules: [:module_2, :module_3],
        edited_modules: []
      }

      patch(call_graph, ir_plt, diff)

      # The calls of the modules that are not removed stay, as in a graph built without the removed
      # modules, and the calls of the removed modules go.
      assert sorted_vertices(call_graph) == [
               :module_2,
               :module_6,
               {:module_1, :fun_a, :arity_a},
               {:module_1, :fun_e, :arity_e},
               {:module_2, :fun_b, :arity_b},
               {:module_3, :fun_f, :arity_f},
               {:module_4, :fun_g, :arity_g},
               {:module_5, :fun_h, :arity_h}
             ]

      assert sorted_edges(call_graph) == [
               {{:module_1, :fun_a, :arity_a}, {:module_2, :fun_b, :arity_b}},
               {{:module_1, :fun_e, :arity_e}, {:module_3, :fun_f, :arity_f}},
               {{:module_4, :fun_g, :arity_g}, :module_2},
               {{:module_5, :fun_h, :arity_h}, :module_6}
             ]
    end

    test "keeps the calls to a removed module of a module that is not edited", %{
      empty_call_graph: call_graph
    } do
      build(call_graph, IR.for_module(Module9))
      add_edge(call_graph, {:module_1, :fun_a, :arity_a}, {Module9, :my_fun_1, 0})

      diff = %{added_modules: [], removed_modules: [Module9], edited_modules: []}
      patch(call_graph, PLT.start(), diff)

      assert has_edge?(call_graph, {:module_1, :fun_a, :arity_a}, {Module9, :my_fun_1, 0})
      refute has_edge?(call_graph, {Module9, :my_fun_1, 0}, {Module9, :my_fun_2, 0})
      refute Module9 in modules(call_graph)
    end

    test "keeps an Erlang function's call to a removed module", %{empty_call_graph: call_graph} do
      build(call_graph, IR.for_module(Module9))
      add_edge(call_graph, {:erlang, :apply, 3}, {Module9, :my_fun_1, 0})

      diff = %{added_modules: [], removed_modules: [Module9], edited_modules: []}
      patch(call_graph, PLT.start(), diff)

      assert has_edge?(call_graph, {:erlang, :apply, 3}, {Module9, :my_fun_1, 0})
    end

    test "drops the call to a removed module that an edited module no longer makes", %{
      empty_call_graph: call_graph
    } do
      ir_plt = PLT.put(PLT.start(), Module9, IR.for_module(Module9))

      build(call_graph, IR.for_module(Module9))
      add_edge(call_graph, {Module9, :my_fun_1, 0}, {:module_1, :fun_a, :arity_a})

      diff = %{added_modules: [], removed_modules: [:module_1], edited_modules: [Module9]}
      patch(call_graph, ir_plt, diff)

      refute has_vertex?(call_graph, {:module_1, :fun_a, :arity_a})
    end

    test "drops a protocol's dispatch edges to a removed implementation", %{
      empty_call_graph: call_graph
    } do
      impl_module = StringCharsModule12

      call_graph
      |> build(IR.for_module(impl_module))
      |> add_edge({String.Chars, :to_string, 1}, {impl_module, :__impl__, 1})
      |> add_edge({String.Chars, :to_string, 1}, {impl_module, :to_string, 1})

      diff = %{added_modules: [], removed_modules: [impl_module], edited_modules: []}
      patch(call_graph, PLT.start(), diff)

      assert module_vertices(call_graph, impl_module) == []
    end

    test "adds protocol dispatch edges when an added module is a protocol implementation", %{
      empty_call_graph: call_graph
    } do
      impl_module = StringCharsModule12
      impl_ir = IR.for_module(impl_module)
      from_vertex = {String.Chars, :to_string, 1}

      # Simulate a previous build that had String.Chars but not Module12:
      # manually add the protocol function vertex without the dispatch edge to Module12.
      add_vertex(call_graph, from_vertex)

      refute has_edge?(call_graph, from_vertex, {impl_module, :__impl__, 1})
      refute has_edge?(call_graph, from_vertex, {impl_module, :to_string, 1})

      # Now patch with Module12 (which has defimpl String.Chars) as an added module
      ir_plt = PLT.put(PLT.start(), impl_module, impl_ir)

      diff = %{
        added_modules: [impl_module],
        removed_modules: [],
        edited_modules: []
      }

      patch(call_graph, ir_plt, diff)

      assert has_edge?(call_graph, from_vertex, {impl_module, :__impl__, 1})
      assert has_edge?(call_graph, from_vertex, {impl_module, :to_string, 1})
    end

    test "reads an added implementation protocol from the PLT" do
      impl_module = StringCharsModule12
      {:ok, info} = PLT.get(module_info_plt_fixture(), impl_module)

      module_info_plt = PLT.clone(module_info_plt_fixture())

      PLT.put(module_info_plt, impl_module, %{
        info
        | implemented_protocol: Protocol1
      })

      call_graph = start(module_info_plt: module_info_plt)
      ir_plt = PLT.put(PLT.start(), impl_module, IR.for_module(impl_module))
      diff = %{added_modules: [impl_module], removed_modules: [], edited_modules: []}

      patch(call_graph, ir_plt, diff)

      # The dispatch edges refreshed are those of the protocol the PLT names.
      assert has_edge?(call_graph, {Protocol1, :my_fun, 1}, {Protocol1.Integer, :__impl__, 1})
      refute has_edge?(call_graph, {String.Chars, :to_string, 1}, {impl_module, :__impl__, 1})
    end

    test "adds protocol dispatch edges when an edited module is a protocol implementation", %{
      empty_call_graph: call_graph
    } do
      impl_module = StringCharsModule12
      impl_ir = IR.for_module(impl_module)
      from_vertex = {String.Chars, :to_string, 1}

      # Simulate a previous build: the protocol function vertex exists and the
      # implementation module was already built (has its own internal edges).
      call_graph
      |> add_vertex(from_vertex)
      |> build(impl_ir)

      # The impl's internal edges exist, but there are no dispatch edges
      # from the protocol to the implementation.
      assert has_vertex?(call_graph, {impl_module, :to_string, 1})
      refute has_edge?(call_graph, from_vertex, {impl_module, :__impl__, 1})
      refute has_edge?(call_graph, from_vertex, {impl_module, :to_string, 1})

      ir_plt = PLT.put(PLT.start(), impl_module, impl_ir)

      diff = %{
        added_modules: [],
        removed_modules: [],
        edited_modules: [impl_module]
      }

      patch(call_graph, ir_plt, diff)

      assert has_edge?(call_graph, from_vertex, {impl_module, :__impl__, 1})
      assert has_edge?(call_graph, from_vertex, {impl_module, :to_string, 1})
    end

    test "adds protocol dispatch edges when a protocol and its implementation are added together",
         %{empty_call_graph: call_graph} do
      ir_plt =
        PLT.start(
          items: [
            {Protocol1, IR.for_module(Protocol1)},
            {Protocol1.Integer, IR.for_module(Protocol1.Integer)}
          ]
        )

      diff = %{
        added_modules: [Protocol1, Protocol1.Integer],
        removed_modules: [],
        edited_modules: []
      }

      patch(call_graph, ir_plt, diff)

      assert has_edge?(call_graph, {Protocol1, :my_fun, 1}, {Protocol1.Integer, :__impl__, 1})
      assert has_edge?(call_graph, {Protocol1, :my_fun, 1}, {Protocol1.Integer, :my_fun, 1})
    end

    test "keeps the edge to the function Protocol.UndefinedError's message calls when the protocol is edited",
         %{empty_call_graph: call_graph} do
      protocol_ir = IR.for_module(Protocol1)
      build(call_graph, protocol_ir)

      diff = %{added_modules: [], removed_modules: [], edited_modules: [Protocol1]}
      patch(call_graph, PLT.put(PLT.start(), Protocol1, protocol_ir), diff)

      assert has_edge?(call_graph, {Protocol1, :impl_for!, 1}, {Protocol1, :__protocol__, 1})
    end

    test "builds no BEAM-built Elixir module but refreshes the protocol dispatch edges of one", %{
      module_info_plt: module_info_plt
    } do
      impl_module = StringCharsModule12
      from_vertex = {String.Chars, :to_string, 1}

      call_graph =
        start(
          module_info_plt: module_info_plt,
          erlang_info_plt: PLT.start(),
          beam_elixir_modules: MapSet.new([impl_module, Module9])
        )

      call_graph
      |> add_vertex(from_vertex)
      |> add_edge({Module9, :my_fun_1, 0}, {:module_1, :fun_a, :arity_a})

      ir_plt =
        PLT.start(
          items: [
            {impl_module, IR.for_module(impl_module)},
            {Module9, IR.for_module(Module9)}
          ]
        )

      diff = %{added_modules: [impl_module], removed_modules: [], edited_modules: [Module9]}

      patch(call_graph, ir_plt, diff)

      assert has_edge?(call_graph, from_vertex, {impl_module, :__impl__, 1})
      assert has_edge?(call_graph, {Module9, :my_fun_1, 0}, {:module_1, :fun_a, :arity_a})
      refute has_vertex?(call_graph, Module9)
      assert modules(call_graph) == MapSet.new()
    end

    test "removes a removed BEAM-built Elixir module" do
      call_graph =
        start(erlang_info_plt: PLT.start(), beam_elixir_modules: MapSet.new([Module47]))

      info = CompiledErlang.info(Module47, @erlang_js_dir)
      build_beam_module(call_graph, Module47, info, nil)

      diff = %{added_modules: [], removed_modules: [Module47], edited_modules: []}

      patch(call_graph, PLT.start(), diff)

      refute call_graph
             |> vertices()
             |> Enum.any?(&match?({Module47, _function, _arity}, &1))

      assert modules(call_graph) == MapSet.new()
    end

    test "updates modules", %{empty_call_graph: call_graph} do
      module_9_ir = IR.for_module(Module9)
      module_10_ir = IR.for_module(Module10)

      ir_plt =
        PLT.start()
        |> PLT.put(Module9, module_9_ir)
        |> PLT.put(Module10, module_10_ir)

      call_graph
      |> add_edge({:module_3, :fun_c, :arity_c}, Module9)
      |> add_edge({:module_1, :fun_a, :arity_a}, {Module9, :my_fun_1, 0})
      |> add_edge({:module_2, :fun_b, :arity_b}, {Module9, :my_fun_2, 0})
      |> add_edge({:module_1, :fun_d, :arity_d}, Module9)
      |> add_edge({Module9, :my_fun_3, 2}, {:module_4, :fun_e, :arity_e})
      |> add_edge({Module10, :my_fun_4, 2}, {:module_5, :fun_f, :arity_f})

      diff = %{
        added_modules: [],
        removed_modules: [],
        edited_modules: [Module9, Module10]
      }

      patch(call_graph, ir_plt, diff)

      assert sorted_vertices(call_graph) == [
               Module9,
               {Module10, :my_fun_3, 0},
               {Module10, :my_fun_4, 0},
               {Module9, :my_fun_1, 0},
               {Module9, :my_fun_2, 0},
               {:module_1, :fun_a, :arity_a},
               {:module_1, :fun_d, :arity_d},
               {:module_2, :fun_b, :arity_b},
               {:module_3, :fun_c, :arity_c},
               {:module_4, :fun_e, :arity_e},
               {:module_5, :fun_f, :arity_f}
             ]

      assert sorted_edges(call_graph) == [
               {{Module10, :my_fun_3, 0}, {Module10, :my_fun_4, 0}},
               {{Module9, :my_fun_1, 0}, {Module9, :my_fun_2, 0}},
               {{:module_1, :fun_a, :arity_a}, {Module9, :my_fun_1, 0}},
               {{:module_1, :fun_d, :arity_d}, Module9},
               {{:module_2, :fun_b, :arity_b}, {Module9, :my_fun_2, 0}},
               {{:module_3, :fun_c, :arity_c}, Module9}
             ]
    end

    test "forgets a removed module", %{empty_call_graph: call_graph} do
      call_graph
      |> build(IR.for_module(Module9))
      |> build(IR.for_module(Module10))

      diff = %{added_modules: [], removed_modules: [Module9], edited_modules: []}
      patch(call_graph, PLT.start(), diff)

      assert modules(call_graph) == MapSet.new([Module10])
    end

    test "keeps an edited module", %{empty_call_graph: call_graph} do
      module_9_ir = IR.for_module(Module9)
      ir_plt = PLT.put(PLT.start(), Module9, module_9_ir)

      build(call_graph, module_9_ir)

      diff = %{added_modules: [], removed_modules: [], edited_modules: [Module9]}
      patch(call_graph, ir_plt, diff)

      assert modules(call_graph) == MapSet.new([Module9])
    end

    test "records an added module", %{empty_call_graph: call_graph} do
      ir_plt = PLT.put(PLT.start(), Module9, IR.for_module(Module9))

      diff = %{added_modules: [Module9], removed_modules: [], edited_modules: []}
      patch(call_graph, ir_plt, diff)

      assert modules(call_graph) == MapSet.new([Module9])
    end

    test "keeps the edges between edited modules that call each other", %{
      empty_call_graph: call_graph
    } do
      modules = [
        Module1,
        Module2,
        Module3,
        Module4,
        Module5,
        Module6,
        Module7,
        Module8,
        Module9,
        Module10,
        Module11,
        Module12
      ]

      ir_plt = PLT.start()

      # Each module calls a function of every other module.
      Enum.each(modules, fn module ->
        calls =
          for other <- modules, other != module do
            %IR.RemoteFunctionCall{
              module: %IR.AtomType{value: other},
              function: :my_fun,
              args: []
            }
          end

        PLT.put(ir_plt, module, %IR.ModuleDefinition{
          module: %IR.AtomType{value: module},
          body: %IR.Block{
            expressions: [
              %IR.FunctionDefinition{
                name: :my_fun,
                arity: 0,
                visibility: :public,
                clause: %IR.FunctionClause{
                  params: [],
                  guards: [],
                  body: %IR.Block{expressions: calls}
                }
              }
            ]
          }
        })
      end)

      Enum.each(modules, &build(call_graph, PLT.get!(ir_plt, &1)))
      graph_before = get_graph(call_graph)

      diff = %{added_modules: [], removed_modules: [], edited_modules: modules}

      # Removing and building each module in one task loses the edges only when the tasks interleave,
      # so a single patch can pass by chance. Over this many patches, some will interleave.
      for _index <- 1..100 do
        patch(call_graph, ir_plt, diff)

        assert get_graph(call_graph) == graph_before
      end
    end

    test "drops an edge between edited modules that the edit takes out", %{
      empty_call_graph: call_graph
    } do
      ir_plt =
        PLT.start()
        |> PLT.put(Module9, IR.for_module(Module9))
        |> PLT.put(Module10, IR.for_module(Module10))

      add_edge(call_graph, {Module9, :my_fun_1, 0}, {Module10, :no_longer_called, 0})

      diff = %{added_modules: [], removed_modules: [], edited_modules: [Module9, Module10]}
      patch(call_graph, ir_plt, diff)

      refute has_vertex?(call_graph, {Module10, :no_longer_called, 0})
    end

    test "patching again with the same diff gives the same graph", %{empty_call_graph: call_graph} do
      ir_plt =
        PLT.start()
        |> PLT.put(Module9, IR.for_module(Module9))
        |> PLT.put(Module10, IR.for_module(Module10))

      call_graph
      |> add_edge({:module_1, :fun_a, :arity_a}, {Module9, :my_fun_1, 0})
      |> add_edge({:module_2, :fun_b, :arity_b}, {Module9, :my_fun_2, 0})
      |> add_edge({:module_3, :fun_c, :arity_c}, {:module_2, :fun_b, :arity_b})
      |> add_edge({Module9, :my_fun_3, 2}, {:module_4, :fun_d, :arity_d})

      diff = %{
        added_modules: [Module10],
        removed_modules: [:module_2],
        edited_modules: [Module9]
      }

      patch(call_graph, ir_plt, diff)
      graph_after_first_patch = get_graph(call_graph)

      patch(call_graph, ir_plt, diff)

      assert get_graph(call_graph) == graph_after_first_patch
    end

    test "removes the dynamic calls of a removed module", %{empty_call_graph: call_graph} do
      build(call_graph, IR.for_module(Module42))

      diff = %{added_modules: [], removed_modules: [Module42], edited_modules: []}
      patch(call_graph, PLT.start(), diff)

      assert vertices(call_graph) == []
    end

    test "replaces the dynamic calls of an edited module", %{empty_call_graph: call_graph} do
      build(call_graph, IR.for_module(Module42))

      # The edit takes the dynamic call out: the module now defines Module9's functions.
      edited_ir = %{IR.for_module(Module9) | module: %IR.AtomType{value: Module42}}
      ir_plt = PLT.put(PLT.start(), Module42, edited_ir)

      diff = %{added_modules: [], removed_modules: [], edited_modules: [Module42]}
      patch(call_graph, ir_plt, diff)

      assert sorted_vertices(call_graph) == [
               {Module42, :my_fun_1, 0},
               {Module42, :my_fun_2, 0}
             ]
    end

    test "replaces the indirect calls of an edited module", %{empty_call_graph: call_graph} do
      module_ir = fn function ->
        fun_def =
          fun_def_ir(%IR.RemoteFunctionCall{
            module: %IR.Variable{name: :module, version: 1},
            function: function,
            args: [%IR.Variable{name: :x, version: 0}]
          })

        %IR.ModuleDefinition{
          module: %IR.AtomType{value: Module1},
          body: %IR.Block{expressions: [fun_def]}
        }
      end

      indirect_call = fn function ->
        {:indirect_call, {Module1, :my_fun, 1}, {nil, function, 1}, [{:param, 0}]}
      end

      build(call_graph, module_ir.(:old_fun))
      assert indirect_calls(call_graph) == [indirect_call.(:old_fun)]

      ir_plt = PLT.put(PLT.start(), Module1, module_ir.(:new_fun))
      diff = %{added_modules: [], removed_modules: [], edited_modules: [Module1]}

      patch(call_graph, ir_plt, diff)

      assert indirect_calls(call_graph) == [indirect_call.(:new_fun)]
    end
  end

  describe "patch_erlang_modules/3" do
    setup do
      [call_graph: start(erlang_info_plt: PLT.start())]
    end

    test "replaces the edges of the changed modules and keeps their callers' edges", %{
      call_graph: call_graph
    } do
      call_graph
      |> build_beam_module(:module_1, erlang_info(%{{:run, 0} => [{:old, :run, 0}]}), nil)
      |> add_edge({Module1, :my_fun, 0}, {:module_1, :run, 0})
      |> add_edge({Module1, :my_fun, 0}, {:module_2, :run, 0})

      info = erlang_info(%{{:run, 0} => [{:new, :run, 0}]})
      assert patch_erlang_modules(call_graph, PLT.start(), %{module_1: info}) == call_graph

      sorted_edges =
        call_graph
        |> edges()
        |> Enum.sort()

      assert sorted_edges == [
               {{Module1, :my_fun, 0}, {:module_1, :run, 0}},
               {{Module1, :my_fun, 0}, {:module_2, :run, 0}},
               {{:module_1, :run, 0}, {:new, :run, 0}}
             ]

      assert PLT.get!(call_graph.erlang_info_plt, :module_1) == info
    end

    test "replaces the edges to the option vertices", %{call_graph: call_graph} do
      light = erlang_info(%{{:run, 0} => [{:io_lib, :format, 2}]})
      heavy = erlang_info(%{{:run, 0} => [{:io_lib, :format, 2}, {:option, :pretty_print}]})

      full_build = fn info ->
        [erlang_info_plt: PLT.start()]
        |> start()
        |> add_non_discoverable_edges()
        |> build_beam_module(:module_1, info, nil)
      end

      call_graph
      |> add_non_discoverable_edges()
      |> build_beam_module(:module_1, light, nil)

      patch_erlang_modules(call_graph, PLT.start(), %{module_1: heavy})
      assert get_graph(call_graph) == get_graph(full_build.(heavy))

      patch_erlang_modules(call_graph, PLT.start(), %{module_1: light})
      assert get_graph(call_graph) == get_graph(full_build.(light))
    end

    test "keeps a gated call when either of its modules changes", %{call_graph: call_graph} do
      from = {:io_lib_format, :print, 12}
      to = {:io_lib_pretty, :print, 2}
      gated_call = gated_call_vertex(:pretty_print, from, to)

      infos = %{
        io_lib_format: erlang_info(%{{:print, 12} => [to]}),
        io_lib_pretty: erlang_info(%{{:print, 2} => []})
      }

      Enum.each(infos, fn {module, info} -> build_beam_module(call_graph, module, info, nil) end)

      for {module, info} <- infos do
        patch_erlang_modules(call_graph, PLT.start(), %{module => info})
        assert sorted_edges(call_graph) == Enum.sort([{from, gated_call}, {gated_call, to}])
      end
    end

    test "replaces the edges between two changed modules", %{call_graph: call_graph} do
      call_graph
      |> build_beam_module(:module_1, erlang_info(%{{:run, 0} => [{:module_2, :old, 0}]}), nil)
      |> build_beam_module(:module_2, erlang_info(%{{:run, 0} => [{:module_1, :run, 0}]}), nil)

      patch_erlang_modules(call_graph, PLT.start(), %{
        module_1: erlang_info(%{{:run, 0} => [{:module_2, :run, 0}]}),
        module_2: erlang_info(%{{:run, 0} => [{:module_1, :run, 0}]})
      })

      sorted_edges =
        call_graph
        |> edges()
        |> Enum.sort()

      assert sorted_edges == [
               {{:module_1, :run, 0}, {:module_2, :run, 0}},
               {{:module_2, :run, 0}, {:module_1, :run, 0}}
             ]
    end

    test "keeps the callers' edges to a module that has no compiled function any more", %{
      call_graph: call_graph
    } do
      call_graph
      |> build_beam_module(:module_1, erlang_info(%{{:run, 0} => [{:old, :run, 0}]}), nil)
      |> add_edge({Module1, :my_fun, 0}, {:module_1, :run, 0})

      patch_erlang_modules(call_graph, PLT.start(), %{
        module_1: %{erlang_info(%{}) | digest: :missing}
      })

      assert edges(call_graph) == [{{Module1, :my_fun, 0}, {:module_1, :run, 0}}]
    end

    test "rebuilds a BEAM-built Elixir module with the dynamic calls of its IR" do
      call_graph =
        start(erlang_info_plt: PLT.start(), beam_elixir_modules: MapSet.new([Module47]))

      ir_plt = PLT.put(PLT.start(), Module47, IR.for_module(Module47))
      info = CompiledErlang.info(Module47, @erlang_js_dir)

      build_beam_module(call_graph, Module47, info, nil)
      patch_erlang_modules(call_graph, ir_plt, %{Module47 => info})

      dynamic_call = {:dynamic_call, {Module47, :my_fun_1, 1}, :__changeset__, 0, {:param, 0}}

      assert has_edge?(call_graph, {Module47, :my_fun_1, 1}, dynamic_call)
      assert Module47 in modules(call_graph)
    end

    test "rebuilds an Elixir module not in the BEAM-built ones without its IR", %{
      call_graph: call_graph
    } do
      ir_plt = PLT.put(PLT.start(), Module47, IR.for_module(Module47))
      info = CompiledErlang.info(Module47, @erlang_js_dir)

      patch_erlang_modules(call_graph, ir_plt, %{Module47 => info})

      assert has_vertex?(call_graph, {Module47, :my_fun_1, 1})

      refute has_edge?(
               call_graph,
               {Module47, :my_fun_1, 1},
               {:dynamic_call, {Module47, :my_fun_1, 1}, :__changeset__, 0, {:param, 0}}
             )
    end

    test "rebuilds a BEAM-built Elixir module with no IR in the IR PLT" do
      call_graph =
        start(erlang_info_plt: PLT.start(), beam_elixir_modules: MapSet.new([Module47]))

      info = CompiledErlang.info(Module47, @erlang_js_dir)

      patch_erlang_modules(call_graph, PLT.start(), %{Module47 => info})

      assert has_vertex?(call_graph, {Module47, :my_fun_1, 1})
      assert Module47 in modules(call_graph)
    end

    test "no changed modules", %{call_graph: call_graph} do
      add_edge(call_graph, {Module1, :my_fun, 0}, {:module_1, :run, 0})

      assert patch_erlang_modules(call_graph, PLT.start(), %{}) == call_graph
      assert edges(call_graph) == [{{Module1, :my_fun, 0}, {:module_1, :run, 0}}]
    end
  end

  describe "protocol_dispatch_dependency_vertices/3" do
    test "retains dispatch helpers of reached protocol functions", %{
      full_call_graph: call_graph
    } do
      graph = get_graph(call_graph)

      result =
        protocol_dispatch_dependency_vertices(
          graph,
          [{String.Chars, :to_string, 1}],
          module_info_plt_fixture()
        )

      assert {String.Chars, :impl_for, 1} in result
      assert {String.Chars, :impl_for!, 1} in result
      assert {String.Chars, :struct_impl_for, 1} in result
      assert {Protocol.UndefinedError, :exception, 1} in result
    end

    test "retains the function Protocol.UndefinedError's message calls, without the implementations it names",
         %{full_call_graph: call_graph, module_info_plt: module_info_plt} do
      result =
        call_graph
        |> get_graph()
        |> protocol_dispatch_dependency_vertices([{Protocol1, :my_fun, 1}], module_info_plt)

      assert {Protocol1, :__protocol__, 1} in result

      implementations = Reflection.list_protocol_implementations(Protocol1, module_info_plt)
      assert Protocol1.Integer in implementations

      refute Enum.any?(result, &(vertex_module(&1) in implementations))
    end

    test "doesn't pull protocol implementations", %{full_call_graph: call_graph} do
      graph = get_graph(call_graph)

      result =
        protocol_dispatch_dependency_vertices(
          graph,
          [{String.Chars, :to_string, 1}],
          module_info_plt_fixture()
        )

      refute {StringCharsModule12, :to_string, 1} in result
      refute {String.Chars.URI, :to_string, 1} in result
    end

    test "returns empty list when no protocol function vertices are given", %{
      full_call_graph: call_graph
    } do
      graph = get_graph(call_graph)

      assert protocol_dispatch_dependency_vertices(
               graph,
               [{Module5, :my_fun, 0}],
               module_info_plt_fixture()
             ) == []
    end
  end

  describe "protocol_dispatch_types/2" do
    test "includes built-in protocol dispatch types" do
      assert protocol_dispatch_types([], module_info_plt_fixture()) ==
               MapSet.new([
                 Any,
                 Atom,
                 BitString,
                 Float,
                 Function,
                 Integer,
                 List,
                 Map,
                 PID,
                 Port,
                 Reference,
                 Tuple
               ])
    end

    test "includes struct modules among module vertices" do
      assert Struct1 in protocol_dispatch_types([Struct1], module_info_plt_fixture())
    end

    test "excludes non-struct modules among module vertices" do
      refute Module1 in protocol_dispatch_types([Module1], module_info_plt_fixture())
    end

    test "excludes non-alias atom vertices" do
      refute :abc in protocol_dispatch_types([:abc], module_info_plt_fixture())
    end

    test "includes modules of __struct__/0 MFAs" do
      assert Struct1 in protocol_dispatch_types(
               [{Struct1, :__struct__, 0}],
               module_info_plt_fixture()
             )
    end

    test "includes modules of __struct__/1 MFAs" do
      assert Struct1 in protocol_dispatch_types(
               [{Struct1, :__struct__, 1}],
               module_info_plt_fixture()
             )
    end

    test "excludes modules of MFAs other than __struct__/0 and __struct__/1" do
      refute Struct1 in protocol_dispatch_types(
               [{Struct1, :my_fun, 1}],
               module_info_plt_fixture()
             )
    end
  end

  test "put_graph", %{empty_call_graph: call_graph} do
    build(call_graph, IR.for_module(Module9))
    graph = Digraph.add_edge(Digraph.new(), :vertex_3, :vertex_4)

    assert put_graph(call_graph, graph) == call_graph
    assert get_graph(call_graph) == graph
    assert modules(call_graph) == MapSet.new([Module9])
  end

  describe "reachable_mfas/5" do
    test "drops the option vertices" do
      graph =
        Digraph.new()
        |> Digraph.add_edge({Module5, :my_fun, 0}, option_by_name_vertex(:pretty_print))
        |> Digraph.add_edge(option_by_name_vertex(:pretty_print), option_vertex(:pretty_print))

      assert reachable_mfas(
               graph,
               [{Module5, :my_fun, 0}],
               MapSet.new(),
               module_info_plt_fixture()
             ) ==
               [{Module5, :my_fun, 0}]
    end

    test "drops the callback call vertex" do
      graph = Digraph.add_edge(Digraph.new(), {Module5, :my_fun, 0}, callback_call_vertex())

      assert reachable_mfas(
               graph,
               [{Module5, :my_fun, 0}],
               MapSet.new(),
               module_info_plt_fixture()
             ) ==
               [{Module5, :my_fun, 0}]
    end

    test "drops OTP vertices and keeps what they lead to" do
      result =
        otp_call_graph_fixture()
        |> get_graph()
        |> reachable_mfas([Module61], MapSet.new(), module_info_plt_fixture())

      assert {Module61, :init, 1} in result
      refute Enum.any?(result, &otp_vertex?/1)
    end

    test "drops MFAs of Elixir-named modules the module info PLT does not know and keeps Erlang ones" do
      graph =
        Digraph.new()
        |> Digraph.add_edge({Module5, :my_fun, 0}, {Collectable.Atom, :into, 1})
        |> Digraph.add_edge({Module5, :my_fun, 0}, {:lists, :reverse, 1})

      result =
        reachable_mfas(graph, [{Module5, :my_fun, 0}], MapSet.new(), module_info_plt_fixture())

      assert Enum.sort(result) == [{Module5, :my_fun, 0}, {:lists, :reverse, 1}]
    end

    test "includes the pretty printer only for the functions that can need it", %{
      empty_call_graph: call_graph
    } do
      call_graph
      |> add_non_discoverable_edges()
      |> build(IR.for_module(Module58))

      for module <- [:beam_lib, :erl_features, :io_lib, :io_lib_format, :io_lib_pretty] do
        build_beam_module(call_graph, module, CompiledErlang.info(module, @erlang_js_dir), nil)
      end

      gated_mfas =
        for {_from, {:io_lib_pretty, _function, _arity} = to} <- FixedOptions.gated_calls(),
            has_vertex?(call_graph, to),
            uniq: true,
            do: to

      assert {:io_lib_pretty, :print, 2} in gated_mfas

      for {function, arity} <- [
            heavy_apply: 1,
            heavy_capture: 0,
            heavy_chars_limit: 1,
            heavy_format: 1,
            heavy_format_by_variable: 2,
            heavy_library_function: 1
          ] do
        reached_mfas = reached_pretty_printer_mfas(call_graph, function, arity)
        assert gated_mfas -- reached_mfas == [], "missing for #{function}/#{arity}"
      end

      for {function, arity} <- [light_apply: 1, light_format: 1] do
        assert reached_pretty_printer_mfas(call_graph, function, arity) == []
      end

      # The module isn't known, so the call itself leads to none of io_lib's functions. Whatever makes
      # it io_lib reaches them.
      add_edge(call_graph, {Module58, :heavy_format_by_name, 2}, {:io_lib, :format, 2})
      reached_mfas = reached_pretty_printer_mfas(call_graph, :heavy_format_by_name, 2)
      assert gated_mfas -- reached_mfas == []
    end

    test "follows a gated call whichever is reached first, the call or the option vertex" do
      template = {ReachTest.Page, :template, 0}
      impl = {ReachTest.Proto.TypeA, :fun, 1}
      gate = {:io_lib_format, :print, 12}
      option = option_vertex(:pretty_print)

      # The implementation is reached a round later than the template that dispatches to it.
      for edges <- [
            [{template, gate}, {impl, option}],
            [{template, option}, {impl, gate}],
            [{template, gate}, {template, option}]
          ] do
        call_graph =
          []
          |> reach_modules_with_format()
          |> reach_full()
          |> add_edges(edges)

        mfas =
          reachable_mfas(
            get_graph(call_graph),
            [template],
            MapSet.new(),
            call_graph.module_info_plt
          )

        assert {:io_lib_pretty, :print, 2} in mfas
        refute Enum.any?(mfas, &match?({:gated_call, _from, _option_vertex, _to}, &1))
      end
    end

    test "adds nothing for an option vertex reached without the gated call" do
      template = {ReachTest.Page, :template, 0}

      call_graph =
        []
        |> reach_modules_with_format()
        |> reach_full()

      list_mfas = fn ->
        graph = get_graph(call_graph)
        reachable_mfas(graph, [template], MapSet.new(), call_graph.module_info_plt)
      end

      mfas_before = list_mfas.()
      add_edge(call_graph, template, option_vertex(:pretty_print))

      assert Enum.sort(list_mfas.()) == Enum.sort(mfas_before)
    end

    test "follows the types and components reached only through a gated call" do
      pretty_callees = [{ReachTest.TypeB, :__struct__, 0}, ReachTest.PrettyComponent]

      build_graph = fn callee ->
        [callee]
        |> reach_modules_with_format(pretty_callees)
        |> Map.put(ReachTest.PrettyComponent, {%{component?: true}, [{:template, 0, []}]})
        |> reach_full()
      end

      light_graph = build_graph.(@light_format)
      heavy_graph = build_graph.(@heavy_format)

      component_mfa = {ReachTest.PrettyComponent, :template, 0}
      refute component_mfa in list_page_mfas_with_analysis(light_graph, ReachTest.Page)
      assert component_mfa in list_page_mfas_with_analysis(heavy_graph, ReachTest.Page)

      refute ReachTest.TypeB in list_page_types_with_analysis(light_graph, ReachTest.Page)
      assert ReachTest.TypeB in list_page_types_with_analysis(heavy_graph, ReachTest.Page)
    end

    test "keeps the records vertex of an Erlang module" do
      graph = Digraph.add_edge(Digraph.new(), {:lists, :reverse, 1}, records_vertex(:lists))

      result =
        reachable_mfas(graph, [{:lists, :reverse, 1}], MapSet.new(), module_info_plt_fixture())

      assert Enum.sort(result) == [records_vertex(:lists), {:lists, :reverse, 1}]
    end

    test "reaches the port that styles ANSI codes from IO.ANSI, but not from IO.puts/1", %{
      full_call_graph: full_call_graph,
      module_info_plt: module_info_plt
    } do
      # As in the graph the bundles are built from: IO.puts/1 would reach IO.ANSI through the Elixir
      # code of functions that are ported.
      graph =
        full_call_graph
        |> clone()
        |> remove_manually_ported_mfas()
        |> get_graph()

      port = {:io, :_style_ansi_text, 2}

      for mfa <- [{IO.ANSI, :red, 0}, {IO.ANSI, :format, 2}] do
        assert port in reachable_mfas(graph, [mfa], MapSet.new(), module_info_plt)
      end

      refute port in reachable_mfas(graph, [{IO, :puts, 1}], MapSet.new(), module_info_plt)
    end

    test "reaches the port that explains format errors from the :io functions that take a format, but not from other printing functions",
         %{
           full_call_graph: full_call_graph,
           module_info_plt: module_info_plt
         } do
      # As in the graph the bundles are built from: the Elixir code of functions that are ported could
      # reach :io.format/2.
      graph =
        full_call_graph
        |> clone()
        |> remove_manually_ported_mfas()
        |> get_graph()

      port = {:erl_stdlib_errors, :_check_io_format, 3}

      for mfa <- [{:io, :format, 2}, {:io, :fwrite, 3}] do
        assert port in reachable_mfas(graph, [mfa], MapSet.new(), module_info_plt)
      end

      for mfa <- [{Enum, :map, 2}, {IO, :inspect, 2}, {IO, :puts, 1}] do
        refute port in reachable_mfas(graph, [mfa], MapSet.new(), module_info_plt)
      end
    end

    test "reaches :io.put_chars/2 from the callers of IO.inspect/3, but not of IO.inspect/1,2", %{
      full_call_graph: full_call_graph,
      module_info_plt: module_info_plt
    } do
      graph =
        full_call_graph
        |> clone()
        |> add_edge({Module5, :my_fun, 1}, {IO, :inspect, 1})
        |> add_edge({Module5, :my_fun, 2}, {IO, :inspect, 2})
        |> add_edge({Module5, :my_fun, 3}, {IO, :inspect, 3})
        |> remove_manually_ported_mfas()
        |> get_graph()

      reaches? = fn mfa ->
        {:io, :put_chars, 2} in reachable_mfas(graph, [mfa], MapSet.new(), module_info_plt)
      end

      assert Enum.filter(1..3, &reaches?.({Module5, :my_fun, &1})) == [3]
    end

    test "reaches :io.put_chars/2 from the callers of Process.group_leader/2, but not of Process.group_leader/0",
         %{full_call_graph: full_call_graph, module_info_plt: module_info_plt} do
      graph =
        full_call_graph
        |> clone()
        |> remove_manually_ported_mfas()
        |> get_graph()

      reaches? = fn mfa ->
        {:io, :put_chars, 2} in reachable_mfas(graph, [mfa], MapSet.new(), module_info_plt)
      end

      assert reaches?.({Process, :group_leader, 2})
      assert reaches?.({:erts_internal, :group_leader, 2})
      refute reaches?.({Process, :group_leader, 0})
    end

    test "reaches :io.put_chars/2 from the callers of Process.unregister/1, but not of IO.warn/1,2 and Process.register/2",
         %{full_call_graph: full_call_graph, module_info_plt: module_info_plt} do
      graph =
        full_call_graph
        |> clone()
        |> add_edge({Module5, :my_fun, 1}, {IO, :warn, 1})
        |> add_edge({Module5, :my_fun, 2}, {IO, :warn, 2})
        |> remove_manually_ported_mfas()
        |> get_graph()

      reaches? = fn mfa ->
        {:io, :put_chars, 2} in reachable_mfas(graph, [mfa], MapSet.new(), module_info_plt)
      end

      assert reaches?.({Process, :unregister, 1})
      refute reaches?.({Process, :register, 2})
      refute Enum.any?(1..2, &reaches?.({Module5, :my_fun, &1}))
    end

    test "drops every Elixir-named MFA without a module info PLT" do
      graph = Digraph.add_edge(Digraph.new(), {Module5, :my_fun, 0}, {:lists, :reverse, 1})

      assert reachable_mfas(graph, [{Module5, :my_fun, 0}], MapSet.new(), nil) == [
               {:lists, :reverse, 1}
             ]
    end

    test "includes implementations for built-in types when their protocol is reached", %{
      full_call_graph: full_call_graph
    } do
      graph =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module5, :my_fun, 0}, {Protocol1, :my_fun, 1})
        |> get_graph()

      result =
        reachable_mfas(graph, [{Module5, :my_fun, 0}], MapSet.new(), module_info_plt_fixture())

      assert {Protocol1, :my_fun, 1} in result
      assert {Protocol1.Integer, :__impl__, 1} in result
      assert {Protocol1.Integer, :my_fun, 1} in result
    end

    test "excludes implementations whose struct type is not reachable", %{
      full_call_graph: full_call_graph
    } do
      graph =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module5, :my_fun, 0}, {Protocol1, :my_fun, 1})
        |> get_graph()

      result =
        reachable_mfas(graph, [{Module5, :my_fun, 0}], MapSet.new(), module_info_plt_fixture())

      struct_1_impl = Module.safe_concat(Protocol1, Struct1)

      refute {struct_1_impl, :__impl__, 1} in result
      refute {struct_1_impl, :my_fun, 1} in result
    end

    test "includes implementations whose struct type is reachable", %{
      full_call_graph: full_call_graph
    } do
      graph =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module5, :my_fun, 0}, {Protocol1, :my_fun, 1})
        |> add_edge({Module5, :my_fun, 0}, Struct1)
        |> get_graph()

      result =
        reachable_mfas(graph, [{Module5, :my_fun, 0}], MapSet.new(), module_info_plt_fixture())

      struct_1_impl = Module.safe_concat(Protocol1, Struct1)

      assert {struct_1_impl, :__impl__, 1} in result
      assert {struct_1_impl, :my_fun, 1} in result
    end

    test "includes implementations whose struct type is in the extra types", %{
      full_call_graph: full_call_graph
    } do
      graph =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module5, :my_fun, 0}, {Protocol1, :my_fun, 1})
        |> get_graph()

      extra_types = MapSet.new([Struct1])

      result =
        reachable_mfas(graph, [{Module5, :my_fun, 0}], extra_types, module_info_plt_fixture())

      struct_1_impl = Module.safe_concat(Protocol1, Struct1)

      assert {struct_1_impl, :__impl__, 1} in result
      assert {struct_1_impl, :my_fun, 1} in result
    end

    test "reaches an opaque module's vertex and nothing through it", %{
      full_call_graph: full_call_graph
    } do
      graph =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module5, :my_fun, 0}, {Protocol1, :my_fun, 1})
        |> add_edge({Module5, :my_fun, 0}, Struct1)
        |> get_graph()

      result =
        reachable_mfas(
          graph,
          [{Module5, :my_fun, 0}],
          MapSet.new(),
          module_info_plt_fixture(),
          opaque_vertices: MapSet.new([Struct1])
        )

      # The vertex is reached, so the type is, and its implementation is entered.
      struct_1_impl = Module.safe_concat(Protocol1, Struct1)

      assert {struct_1_impl, :__impl__, 1} in result
      assert {struct_1_impl, :my_fun, 1} in result

      refute {Struct1, :__struct__, 0} in result
      refute {Struct1, :__struct__, 1} in result
    end

    test "walks through every module's vertex by default", %{full_call_graph: full_call_graph} do
      graph =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module5, :my_fun, 0}, Struct1)
        |> get_graph()

      result =
        reachable_mfas(graph, [{Module5, :my_fun, 0}], MapSet.new(), module_info_plt_fixture())

      assert {Struct1, :__struct__, 0} in result
      assert {Struct1, :__struct__, 1} in result
    end

    test "enters every implementation of a protocol that is not among the opaque ones", %{
      full_call_graph: full_call_graph
    } do
      graph =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module5, :my_fun, 0}, {Protocol1, :my_fun, 1})
        |> get_graph()

      result =
        reachable_mfas(
          graph,
          [{Module5, :my_fun, 0}],
          MapSet.new(),
          module_info_plt_fixture(),
          opaque_protocols: MapSet.new([String.Chars])
        )

      # No code reached names Struct1.
      struct_1_impl = Module.safe_concat(Protocol1, Struct1)

      assert {Protocol1, :my_fun, 1} in result
      assert {struct_1_impl, :__impl__, 1} in result
      assert {struct_1_impl, :my_fun, 1} in result
    end

    test "excludes implementations whose struct type is not reachable for a protocol among the opaque ones",
         %{full_call_graph: full_call_graph} do
      graph =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module5, :my_fun, 0}, {Protocol1, :my_fun, 1})
        |> get_graph()

      result =
        reachable_mfas(
          graph,
          [{Module5, :my_fun, 0}],
          MapSet.new(),
          module_info_plt_fixture(),
          opaque_protocols: MapSet.new([Protocol1])
        )

      struct_1_impl = Module.safe_concat(Protocol1, Struct1)

      assert {Protocol1, :my_fun, 1} in result
      refute {struct_1_impl, :__impl__, 1} in result
      refute {struct_1_impl, :my_fun, 1} in result
    end

    test "excludes implementations whose struct type is reachable with enter_struct_impls?: false",
         %{full_call_graph: full_call_graph} do
      graph =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module5, :my_fun, 0}, {Protocol1, :my_fun, 1})
        |> add_edge({Module5, :my_fun, 0}, Struct1)
        |> get_graph()

      result =
        reachable_mfas(
          graph,
          [{Module5, :my_fun, 0}],
          MapSet.new(),
          module_info_plt_fixture(),
          enter_struct_impls?: false
        )

      struct_1_impl = Module.safe_concat(Protocol1, Struct1)

      assert {Protocol1, :my_fun, 1} in result
      refute {struct_1_impl, :__impl__, 1} in result
      refute {struct_1_impl, :my_fun, 1} in result
    end

    test "excludes implementations whose struct type is in the extra types with enter_struct_impls?: false",
         %{full_call_graph: full_call_graph} do
      graph =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module5, :my_fun, 0}, {Protocol1, :my_fun, 1})
        |> get_graph()

      extra_types = MapSet.new([Struct1])

      result =
        reachable_mfas(
          graph,
          [{Module5, :my_fun, 0}],
          extra_types,
          module_info_plt_fixture(),
          enter_struct_impls?: false
        )

      struct_1_impl = Module.safe_concat(Protocol1, Struct1)

      refute {struct_1_impl, :__impl__, 1} in result
      refute {struct_1_impl, :my_fun, 1} in result
    end

    test "includes implementations for built-in types with enter_struct_impls?: false", %{
      full_call_graph: full_call_graph
    } do
      graph =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module5, :my_fun, 0}, {Protocol1, :my_fun, 1})
        |> add_edge({Module5, :my_fun, 0}, Struct1)
        |> get_graph()

      result =
        reachable_mfas(
          graph,
          [{Module5, :my_fun, 0}],
          MapSet.new(),
          module_info_plt_fixture(),
          enter_struct_impls?: false
        )

      assert {Protocol1.Integer, :__impl__, 1} in result
      assert {Protocol1.Integer, :my_fun, 1} in result
    end

    test "reaches fixpoint when implementation code makes further types reachable", %{
      full_call_graph: full_call_graph
    } do
      struct_1_impl = Module.safe_concat(Protocol1, Struct1)

      graph =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module5, :my_fun, 0}, {Protocol1, :my_fun, 1})
        |> add_edge({Module5, :my_fun, 0}, {String.Chars, :to_string, 1})
        |> add_edge({Module5, :my_fun, 0}, Struct1)
        |> add_edge({struct_1_impl, :my_fun, 1}, Module12)
        |> get_graph()

      result =
        reachable_mfas(graph, [{Module5, :my_fun, 0}], MapSet.new(), module_info_plt_fixture())

      assert {StringCharsModule12, :__impl__, 1} in result
      assert {StringCharsModule12, :to_string, 1} in result
    end

    test "includes an implementation reached both directly and via dispatch exactly once", %{
      full_call_graph: full_call_graph
    } do
      struct_1_impl = Module.safe_concat(Protocol1, Struct1)

      graph =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module5, :my_fun, 0}, {Protocol1, :my_fun, 1})
        |> add_edge({Module5, :my_fun, 0}, {struct_1_impl, :my_fun, 1})
        |> add_edge({Module5, :my_fun, 0}, Struct1)
        |> get_graph()

      result =
        reachable_mfas(graph, [{Module5, :my_fun, 0}], MapSet.new(), module_info_plt_fixture())

      assert Enum.count(result, &(&1 == {struct_1_impl, :my_fun, 1})) == 1
    end

    test "retains dispatch helper MFAs of reached protocols", %{
      full_call_graph: full_call_graph
    } do
      graph =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module5, :my_fun, 0}, {String.Chars, :to_string, 1})
        |> get_graph()

      result =
        reachable_mfas(graph, [{Module5, :my_fun, 0}], MapSet.new(), module_info_plt_fixture())

      assert {String.Chars, :impl_for, 1} in result
      assert {String.Chars, :impl_for!, 1} in result
      assert {String.Chars, :struct_impl_for, 1} in result
      assert {Protocol.UndefinedError, :exception, 1} in result
    end

    # trust_html/1 runs on the client too, while the rest of Hologram.Template builds templates at
    # compile time and has no business in a bundle.
    test "reaches trust_html/1 without the template parser", %{full_call_graph: full_call_graph} do
      result =
        reachable_mfas(
          get_graph(full_call_graph),
          [{Hologram.Template, :trust_html, 1}],
          MapSet.new(),
          module_info_plt_fixture()
        )

      assert {Hologram.Template, :trust_html, 1} in result
      assert {:erlang, :iolist_to_binary, 1} in result
      refute {Hologram.Template, :dom_ast, 1} in result

      refute Enum.any?(result, fn {module, _fun, _arity} ->
               module in [
                 Hologram.Template.DOM,
                 Hologram.Template.HTMLNormalizer,
                 Hologram.Template.Parser,
                 Hologram.Template.Tokenizer
               ]
             end)
    end

    test "excludes module vertices from the result", %{full_call_graph: full_call_graph} do
      graph =
        full_call_graph
        |> CallGraph.clone()
        |> add_edge({Module5, :my_fun, 0}, Struct1)
        |> get_graph()

      result =
        reachable_mfas(graph, [{Module5, :my_fun, 0}], MapSet.new(), module_info_plt_fixture())

      refute Enum.any?(result, &is_atom/1)
    end
  end

  test "records_vertex/1" do
    assert records_vertex(:my_module) == {:my_module, :"$records", 0}
  end

  describe "records_vertex?/1" do
    test "records vertex" do
      assert records_vertex?(records_vertex(:my_module))
    end

    test "function" do
      refute records_vertex?({:my_module, :records, 0})
    end
  end

  test "remote_incoming_edges/2", %{empty_call_graph: call_graph} do
    from = {:module_10, :fun_j, :arity_j}
    gated_call = gated_call_vertex(:pretty_print, from, {:module_2, :fun_b, :arity_b})

    own_from = {:module_2, :fun_k, :arity_k}
    own_gated_call = gated_call_vertex(:pretty_print, own_from, {:module_2, :fun_b, :arity_b})

    call_graph
    |> add_edge(gated_call, {:module_2, :fun_b, :arity_b})
    |> add_edge(own_gated_call, {:module_2, :fun_b, :arity_b})
    |> add_edge({:module_1, :fun_a, :arity_a}, {:module_2, :fun_b, :arity_b})
    |> add_edge({:module_3, :fun_c, :arity_c}, {:module_2, :fun_d, :arity_d})
    |> add_edge({:module_4, :fun_e, :arity_e}, :module_2)
    |> add_edge({:module_5, :fun_f, :arity_f}, :module_2)
    |> add_edge({:module_6, :fun_g, :arity_g}, {:module_7, :fun_h, :arity_h})
    |> add_edge({:module_8, :fun_i, :arity_i}, :module_9)

    result =
      call_graph
      |> remote_incoming_edges(:module_2)
      |> Enum.sort()

    assert result == [
             {{:module_1, :fun_a, :arity_a}, {:module_2, :fun_b, :arity_b}},
             {{:module_3, :fun_c, :arity_c}, {:module_2, :fun_d, :arity_d}},
             {{:module_4, :fun_e, :arity_e}, :module_2},
             {{:module_5, :fun_f, :arity_f}, :module_2},
             {gated_call, {:module_2, :fun_b, :arity_b}}
           ]
  end

  describe "remove_manually_ported_mfas/1" do
    setup %{full_call_graph: call_graph} do
      call_graph_clone =
        call_graph
        |> CallGraph.clone()
        |> remove_manually_ported_mfas()

      [call_graph: call_graph_clone]
    end

    test "excludes Elixir functions which are ported manually", %{call_graph: call_graph} do
      refute CallGraph.has_vertex?(call_graph, {Kernel, :inspect, 1})
    end

    test "includes functions which are not ported manually", %{call_graph: call_graph} do
      assert CallGraph.has_vertex?(call_graph, {Kernel, :hd, 1})
    end
  end

  describe "remove_runtime_mfas!/2" do
    test "removes the runtime MFAs and keeps the rest", %{
      full_call_graph: full_call_graph,
      runtime_mfas: runtime_mfas
    } do
      call_graph = CallGraph.clone(full_call_graph)

      CallGraph.add_edge(call_graph, :my_vertex_1, :my_vertex_2)

      CallGraph.remove_runtime_mfas!(call_graph, runtime_mfas)

      assert CallGraph.has_edge?(call_graph, :my_vertex_1, :my_vertex_2)

      assert runtime_mfas != []

      Enum.each(runtime_mfas, fn mfa ->
        refute CallGraph.has_vertex?(call_graph, mfa)
      end)
    end

    test "gives the graph removing the vertices gives", %{
      full_call_graph: full_call_graph,
      runtime_mfas: runtime_mfas
    } do
      expected =
        full_call_graph
        |> CallGraph.get_graph()
        |> Digraph.remove_vertices(runtime_mfas)

      result =
        full_call_graph
        |> CallGraph.clone()
        |> remove_runtime_mfas!(runtime_mfas)
        |> CallGraph.get_graph()

      assert runtime_mfas != []
      assert result == expected
    end

    test "a page that can need a gated function the runtime leaves out has it" do
      from = {:io_lib_format, :print, 12}
      to = {:io_lib_pretty, :print, 2}

      list_mfas = fn callee ->
        [callee]
        |> reach_modules_with_format()
        |> reach_full()
        |> remove_runtime_mfas!(@format_mfas)
        |> list_page_mfas_with_analysis(ReachTest.Page)
      end

      heavy_mfas = list_mfas.(@heavy_format)
      assert to in heavy_mfas
      refute from in heavy_mfas

      refute to in list_mfas.(@light_format)
    end

    test "replaces the runtime's gated calls with edges from the option vertex" do
      from = {:io_lib_format, :print, 12}
      to = {:io_lib_pretty, :print, 2}

      build_graph = fn ->
        gated_call = gated_call_vertex(:pretty_print, from, to)

        start()
        |> add_edge(from, gated_call)
        |> add_edge(gated_call, to)
        |> add_edge(to, {MyModule, :fun, 0})
      end

      call_graph = remove_runtime_mfas!(build_graph.(), [from])

      assert sorted_edges(call_graph) == [
               {option_vertex(:pretty_print), to},
               {to, {MyModule, :fun, 0}}
             ]

      call_graph_without_both = remove_runtime_mfas!(build_graph.(), [from, to])
      assert vertices(call_graph_without_both) == [{MyModule, :fun, 0}]
    end

    test "leaves no empty neighbour map", %{
      full_call_graph: full_call_graph,
      runtime_mfas: runtime_mfas
    } do
      graph =
        full_call_graph
        |> CallGraph.clone()
        |> remove_runtime_mfas!(runtime_mfas)
        |> CallGraph.get_graph()

      assert Enum.all?(graph.outgoing_edges, fn {_vertex, targets} -> map_size(targets) > 0 end)
      assert Enum.all?(graph.incoming_edges, fn {_vertex, sources} -> map_size(sources) > 0 end)
    end
  end

  test "remove_vertex/2", %{empty_call_graph: call_graph} do
    call_graph
    |> add_vertex(:vertex_1)
    |> add_vertex(:vertex_2)
    |> add_vertex(:vertex_3)
    |> add_edge(:vertex_1, :vertex_2)
    |> add_edge(:vertex_2, :vertex_3)
    |> add_edge(:vertex_3, :vertex_1)
    |> remove_vertex(:vertex_2)

    assert has_vertex?(call_graph, :vertex_1)
    refute has_vertex?(call_graph, :vertex_2)
    assert has_vertex?(call_graph, :vertex_3)

    refute has_edge?(call_graph, :vertex_1, :vertex_2)
    refute has_edge?(call_graph, :vertex_2, :vertex_3)
    assert has_edge?(call_graph, :vertex_3, :vertex_1)
  end

  test "remove_vertices/2", %{empty_call_graph: call_graph} do
    call_graph
    |> add_vertex(:vertex_1)
    |> add_vertex(:vertex_2)
    |> add_vertex(:vertex_3)
    |> add_vertex(:vertex_4)
    |> add_edge(:vertex_1, :vertex_2)
    |> add_edge(:vertex_2, :vertex_3)
    |> add_edge(:vertex_3, :vertex_4)
    |> add_edge(:vertex_4, :vertex_1)
    |> remove_vertices([:vertex_2, :vertex_3])

    assert has_vertex?(call_graph, :vertex_1)
    refute has_vertex?(call_graph, :vertex_2)
    refute has_vertex?(call_graph, :vertex_3)
    assert has_vertex?(call_graph, :vertex_4)

    refute has_edge?(call_graph, :vertex_1, :vertex_2)
    refute has_edge?(call_graph, :vertex_2, :vertex_3)
    refute has_edge?(call_graph, :vertex_3, :vertex_4)
    assert has_edge?(call_graph, :vertex_4, :vertex_1)
  end

  # How the runtime's dynamic calls are resolved is tested with Hologram.Compiler.DynamicCallGate.
  describe "runtime_analysis/1" do
    setup %{full_call_graph: call_graph} do
      [runtime_analysis: runtime_analysis(call_graph)]
    end

    test "mfas are the runtime's MFAs", %{
      full_call_graph: call_graph,
      runtime_analysis: result
    } do
      assert result.mfas == list_runtime_mfas(call_graph)
    end

    test "mfas hold implementations for built-in types", %{runtime_analysis: result} do
      assert {Enumerable.List, :__impl__, 1} in result.mfas
      assert {Enumerable.List, :reduce, 3} in result.mfas
    end

    test "mfas hold no implementation for a struct type only a page's code names", %{
      full_call_graph: call_graph
    } do
      result =
        call_graph
        |> CallGraph.clone()
        |> add_edge({Module17, :template, 0}, Module12)
        |> runtime_analysis()

      refute Module12 in result.types

      refute {StringCharsModule12, :__impl__, 1} in result.mfas
      refute {StringCharsModule12, :to_string, 1} in result.mfas
    end

    # Which structs the runtime's functions name depends on the Elixir version (Enum.into/2 names
    # MapSet from 1.20 on), so a runtime entry is made to name a fixture struct.
    test "mfas hold the implementations for the struct types the runtime's code names", %{
      full_call_graph: call_graph
    } do
      result =
        call_graph
        |> CallGraph.clone()
        |> add_edge({Enum, :to_list, 1}, Module12)
        |> runtime_analysis()

      assert {StringCharsModule12, :__impl__, 1} in result.mfas
      assert {StringCharsModule12, :to_string, 1} in result.mfas
    end

    test "mfas hold no server-only function and nothing it calls", %{
      full_call_graph: call_graph
    } do
      result =
        call_graph
        |> CallGraph.clone()
        |> add_edge({Enum, :to_list, 1}, Module12)
        |> add_edge({StringCharsModule12, :to_string, 1}, {Hologram.DB, :sql, 1})
        |> runtime_analysis()

      assert {StringCharsModule12, :to_string, 1} in result.mfas

      refute {Hologram.DB, :sql, 1} in result.mfas
      refute {Hologram.DB, :sql, 3} in result.mfas
      assert driver_mfas(result.mfas) == []
    end

    # A broadcast-referenced component's client code is runtime code, so a struct it names is one
    # the runtime's code names.
    test "types hold a struct type a broadcast-referenced component's client code names", %{
      full_call_graph: call_graph
    } do
      result =
        call_graph
        |> CallGraph.clone()
        |> add_edge({Module13, :my_fun, 0}, {Realtime, :broadcast_action, 3})
        |> add_edge({Module13, :my_fun, 0}, Module38)
        |> add_edge({Module38, :template, 0}, Module12)
        |> runtime_analysis()

      assert Module12 in result.types

      assert {StringCharsModule12, :__impl__, 1} in result.mfas
      assert {StringCharsModule12, :to_string, 1} in result.mfas
    end

    test "types hold no built-in type", %{runtime_analysis: result} do
      refute Integer in result.types
      refute List in result.types
    end

    test "types hold the struct types the runtime's code names", %{
      full_call_graph: call_graph
    } do
      result =
        call_graph
        |> CallGraph.clone()
        |> add_edge({Enum, :to_list, 1}, Module12)
        |> runtime_analysis()

      assert Module12 in result.types
    end
  end

  describe "runtime_dynamic_calls/3" do
    test "opens the reflection functions the runtime's functions call on unnamed modules", %{
      empty_call_graph: call_graph
    } do
      # No runtime function calls either function, so their parameters can hold anything.
      call_graph
      |> build(IR.for_module(Module42))
      |> add_edge(
        {:module_1, :fun_a, 1},
        {:dynamic_call, {:module_1, :fun_a, 1}, :__struct__, 1, :open}
      )
      |> add_edge(
        {:module_1, :fun_a, 1},
        {:dynamic_call, {:module_1, :fun_a, 1}, :__schema__, 2, {:param, 0}}
      )

      runtime_mfas = [{Module42, :my_fun, 1}, {:module_1, :fun_a, 1}]
      result = runtime_dynamic_calls(call_graph, runtime_mfas, PLT.start())

      assert result == %{
               exception_message_callers: [],
               exposed: %{},
               indirect_calls: [],
               open: MapSet.new([{:__changeset__, 0}, {:__schema__, 2}, {:__struct__, 1}]),
               page_callers: %{},
               struct_impls: []
             }
    end

    # erlc inlines inlined/1 into calling_inlined_with_param/1, which passes it a value from state, so
    # the graph shows only the caller passing a written module.
    test "follows the callers of a BEAM-built Elixir module's functions through its IR" do
      module = Hologram.Test.Fixtures.Compiler.DynamicCallGate.Module3

      call_graph =
        start(erlang_info_plt: PLT.start(), beam_elixir_modules: MapSet.new([module]))

      info = CompiledErlang.info(module, @erlang_js_dir)
      build_beam_module(call_graph, module, info, IR.for_module(module))

      runtime_mfas = [
        {module, :calling_inlined_with_literal, 0},
        {module, :calling_inlined_with_param, 1},
        {module, :inlined, 1},
        {module, :through_inlined, 1}
      ]

      result = runtime_dynamic_calls(call_graph, runtime_mfas, PLT.start())

      assert result.open == MapSet.new([{:__changeset__, 0}])
    end

    # The child spec passes start_link/1 a written module, which keeps its site closed when it counts.
    test "reads child specs with the call graph's pausable execution setting" do
      module = Hologram.Test.Fixtures.Compiler.DynamicCallGate.Module4
      worker = Hologram.Test.Fixtures.Compiler.DynamicCallGate.Module5
      runtime_mfas = [{module, :child_with_literal, 0}, {worker, :start_link, 1}]

      call_graph = %{start() | pausable_execution?: true}
      build(call_graph, IR.for_module(module))
      build(call_graph, IR.for_module(worker))

      assert runtime_dynamic_calls(call_graph, runtime_mfas, PLT.start()).open == MapSet.new()

      call_graph_with_setting_off = %{call_graph | pausable_execution?: false}

      assert runtime_dynamic_calls(call_graph_with_setting_off, runtime_mfas, PLT.start()).open ==
               MapSet.new([{:__changeset__, 0}])
    end

    test "gives the callers of Exception.message/1 outside the runtime", %{
      empty_call_graph: call_graph
    } do
      add_edges(call_graph, [
        {{:module_2, :fun_b, 1}, {Exception, :message, 1}},
        {{:module_1, :fun_a, 1}, {Exception, :message, 1}},
        {{Exception, :format, 3}, {Exception, :message, 1}}
      ])

      runtime_mfas = [{Exception, :format, 3}, {Exception, :message, 1}]
      result = runtime_dynamic_calls(call_graph, runtime_mfas, PLT.start())

      assert result.exception_message_callers == [{:module_1, :fun_a, 1}, {:module_2, :fun_b, 1}]
    end

    test "gives the struct implementations of the runtime's protocol functions" do
      modules = Map.put(reach_modules(), ReachTest.Proto.Integer, reach_impl(Integer, []))
      call_graph = reach_full(modules)
      add_edge(call_graph, {ReachTest.Proto, :fun, 1}, {ReachTest.Proto.Integer, :__impl__, 1})

      # TypeA's implementation is the runtime's in part, and TypeB's not at all.
      runtime_mfas = [{ReachTest.Proto, :fun, 1}, {ReachTest.Proto.TypeA, :__impl__, 1}]

      assert runtime_dynamic_calls(call_graph, runtime_mfas, PLT.start()).struct_impls == [
               {ReachTest.Proto.TypeA, [{ReachTest.Proto.TypeA, :fun, 1}]},
               {ReachTest.Proto.TypeB,
                [{ReachTest.Proto.TypeB, :__impl__, 1}, {ReachTest.Proto.TypeB, :fun, 1}]}
             ]
    end

    test "leaves out a struct implementation the runtime holds and a protocol it does not call" do
      call_graph = reach_full(Map.merge(reach_modules(), reach_proto3_modules()))

      runtime_mfas = [
        {ReachTest.Proto, :fun, 1},
        {ReachTest.Proto.TypeA, :__impl__, 1},
        {ReachTest.Proto.TypeA, :fun, 1}
      ]

      assert [{ReachTest.Proto.TypeB, _vertices}] =
               runtime_dynamic_calls(call_graph, runtime_mfas, PLT.start()).struct_impls
    end

    test "ignores the dynamic calls of functions outside the runtime", %{
      empty_call_graph: call_graph
    } do
      call_graph
      |> build(IR.for_module(Module42))
      |> add_vertex({:module_1, :fun_a, 1})

      assert runtime_dynamic_calls(call_graph, [{:module_1, :fun_a, 1}], PLT.start()) == %{
               exception_message_callers: [],
               exposed: %{},
               indirect_calls: [],
               open: MapSet.new(),
               page_callers: %{},
               struct_impls: []
             }
    end
  end

  describe "server_callback_analysis_by_templatable/3" do
    test "returns an entry for each given templatable" do
      graph =
        Digraph.new()
        |> Digraph.add_edge({Module2, :init, 3}, Struct1)
        |> Digraph.add_edge({Module4, :command, 3}, Module12)

      result =
        server_callback_analysis_by_templatable(
          graph,
          [Module2, Module4],
          module_info_plt_fixture()
        )

      analyzed_templatables =
        result
        |> Map.keys()
        |> Enum.sort()

      assert analyzed_templatables == [Module2, Module4]
    end

    test "harvests dispatch types from the templatable's own server entries only" do
      graph =
        Digraph.new()
        |> Digraph.add_edge({Module2, :init, 3}, Struct1)
        |> Digraph.add_edge({Module4, :command, 3}, Module12)

      result =
        server_callback_analysis_by_templatable(
          graph,
          [Module2, Module4],
          module_info_plt_fixture()
        )

      assert Struct1 in result[Module2].dispatch_types
      refute Module12 in result[Module2].dispatch_types

      assert Module12 in result[Module4].dispatch_types
      refute Struct1 in result[Module4].dispatch_types
    end

    test "collects component modules referenced in the templatable's own server callbacks" do
      graph =
        Digraph.new()
        |> Digraph.add_edge({Module2, :init, 3}, Module15)
        |> Digraph.add_edge({Module4, :command, 3}, Module3)

      result =
        server_callback_analysis_by_templatable(
          graph,
          [Module2, Module4],
          module_info_plt_fixture()
        )

      assert result[Module2].server_referenced_components == [Module15]
      assert result[Module4].server_referenced_components == [Module3]
    end

    test "doesn't collect non-component modules referenced in server callbacks" do
      graph = Digraph.add_edge(Digraph.new(), {Module2, :init, 3}, Module5)

      result =
        server_callback_analysis_by_templatable(graph, [Module2], module_info_plt_fixture())

      assert result[Module2].server_referenced_components == []
    end

    test "doesn't collect page modules referenced in server callbacks" do
      graph = Digraph.add_edge(Digraph.new(), {Module2, :init, 3}, Module14)

      result =
        server_callback_analysis_by_templatable(graph, [Module2], module_info_plt_fixture())

      assert result[Module2].server_referenced_components == []
    end

    test "doesn't collect component modules reachable only through protocol function vertices" do
      graph =
        Digraph.new()
        |> Digraph.add_edge({Module2, :init, 3}, {Protocol1, :my_fun, 1})
        |> Digraph.add_edge({Protocol1, :my_fun, 1}, Module15)

      result =
        server_callback_analysis_by_templatable(graph, [Module2], module_info_plt_fixture())

      assert result[Module2].server_referenced_components == []
    end

    test "doesn't traverse through OTP vertices" do
      result =
        otp_call_graph_fixture()
        |> add_edge({Module2, :command, 3}, Module61)
        |> get_graph()
        |> server_callback_analysis_by_templatable([Module2], module_info_plt_fixture())

      # Module4 and Struct1 are used only by Module61's callbacks.
      assert result[Module2].server_referenced_components == []
      refute Struct1 in result[Module2].dispatch_types
    end
  end

  describe "start/1" do
    test "default graph opt" do
      assert %CallGraph{pid: pid} = call_graph = start()
      assert is_pid(pid)
      assert get_graph(call_graph) == Digraph.new()
    end

    test "graph opt specified" do
      graph = Digraph.add_vertex(Digraph.new(), :my_vertex)

      assert %CallGraph{pid: pid} = call_graph = start(graph: graph)
      assert is_pid(pid)
      assert get_graph(call_graph) == graph
    end

    test "default modules opt" do
      assert modules(start()) == MapSet.new()
    end

    test "modules opt specified" do
      modules = MapSet.new([Module9])

      assert modules(start(modules: modules)) == modules
    end

    test "default Erlang opts" do
      assert %CallGraph{erlang_info_plt: nil, erlang_js_dir: nil} = start()
    end

    test "Erlang opts specified" do
      erlang_info_plt = PLT.start()

      assert %CallGraph{erlang_info_plt: ^erlang_info_plt, erlang_js_dir: "my_dir"} =
               start(erlang_info_plt: erlang_info_plt, erlang_js_dir: "my_dir")
    end

    test "default beam_elixir_modules opt" do
      assert %CallGraph{beam_elixir_modules: beam_elixir_modules} = start()
      assert beam_elixir_modules == MapSet.new()
    end

    test "beam_elixir_modules opt specified" do
      beam_elixir_modules = MapSet.new([Module9])

      assert %CallGraph{beam_elixir_modules: ^beam_elixir_modules} =
               start(erlang_info_plt: PLT.start(), beam_elixir_modules: beam_elixir_modules)
    end

    test "beam_elixir_modules opt set to :all" do
      assert %CallGraph{beam_elixir_modules: :all} =
               start(erlang_info_plt: PLT.start(), beam_elixir_modules: :all)
    end

    test "beam_elixir_modules opt set to :all without an Erlang info PLT" do
      assert_raise ArgumentError, "BEAM-built Elixir modules need an Erlang info PLT", fn ->
        start(beam_elixir_modules: :all)
      end
    end

    test "beam_elixir_modules opt specified without an Erlang info PLT" do
      assert_raise ArgumentError, "BEAM-built Elixir modules need an Erlang info PLT", fn ->
        start(beam_elixir_modules: MapSet.new([Module9]))
      end
    end

    test "default module_info_plt opt" do
      assert %CallGraph{module_info_plt: nil} = start()
    end

    test "module_info_plt opt specified" do
      module_info_plt = PLT.start()

      assert %CallGraph{module_info_plt: ^module_info_plt} =
               start(module_info_plt: module_info_plt)
    end
  end

  test "stop/1" do
    %{pid: pid} = call_graph = start()

    assert stop(call_graph) == :ok
    refute Process.alive?(pid)
  end

  describe "turn_off_option_rules/2" do
    setup do
      from = {:io_lib_format, :print, 12}
      gated_call = gated_call_vertex(:pretty_print, from, @pretty_print)

      call_graph =
        start()
        |> add_edge({:io_lib, :format, 2}, from)
        |> add_edge(from, gated_call)
        |> add_edge(gated_call, @pretty_print)

      [call_graph: call_graph, from: from]
    end

    test "adds a plain edge for each gated call of the given rules", %{
      call_graph: call_graph,
      from: from
    } do
      edges = sorted_edges(call_graph)

      assert turn_off_option_rules(call_graph, []) == call_graph
      assert sorted_edges(call_graph) == edges

      turn_off_option_rules(call_graph, [:unknown_feature])
      assert sorted_edges(call_graph) == edges

      turn_off_option_rules(call_graph, MapSet.new([:pretty_print]))
      assert sorted_edges(call_graph) == Enum.sort([{from, @pretty_print} | edges])
    end

    test "gives a guarded function the edge of the gated call the runtime makes", %{
      call_graph: call_graph,
      from: from
    } do
      call_graph
      |> remove_runtime_mfas!([from])
      |> turn_off_option_rules([:pretty_print])

      assert sorted_edges(call_graph) == [
               {option_vertex(:pretty_print), @pretty_print},
               {{:io_lib, :format, 2}, @pretty_print}
             ]
    end

    test "adds nothing when the runtime has the gated function", %{
      call_graph: call_graph,
      from: from
    } do
      call_graph
      |> remove_runtime_mfas!([from, @pretty_print])
      |> turn_off_option_rules([:pretty_print])

      assert sorted_edges(call_graph) == []
    end
  end

  test "vertices/1", %{empty_call_graph: call_graph} do
    call_graph
    |> add_edge(:vertex_4, :vertex_5)
    |> add_vertex(:vertex_1)
    |> add_edge(:vertex_2, :vertex_3)

    result = vertices(call_graph)

    assert Enum.count(result) == 5
    assert :vertex_1 in result
    assert :vertex_2 in result
    assert :vertex_3 in result
    assert :vertex_4 in result
    assert :vertex_5 in result
  end

  describe "vertex_module/1" do
    test "MFA" do
      assert vertex_module({Module1, :my_fun, 2}) == Module1
    end

    test "module" do
      assert vertex_module(Module1) == Module1
    end

    test "dynamic call" do
      site = {:dynamic_call, {Module1, :my_fun, 2}, :__struct__, 0, :open}

      assert vertex_module(site) == Module1
    end

    test "gated call" do
      gated_call = gated_call_vertex(:pretty_print, {Module1, :my_fun, 2}, {Module5, :build, 1})

      assert vertex_module(gated_call) == Module1
    end

    test "indirect call" do
      indirect_call = {:indirect_call, {Module1, :my_fun, 2}, {Module5, :build, 1}, nil}

      assert vertex_module(indirect_call) == Module1
    end
  end

  describe "with_shared_graph/2" do
    # The shared key under which the given graph is stored, found by the graph, which each test
    # makes unique with a fresh reference vertex, so tests running meanwhile cannot be mistaken
    # for it.
    defp shared_graph_key(graph) do
      Enum.find_value(:persistent_term.get(), fn
        {{CallGraph, _ref} = key, ^graph} -> key
        _other -> nil
      end)
    end

    setup %{empty_call_graph: call_graph} do
      add_edge(call_graph, make_ref(), :vertex_1)

      :ok
    end

    test "the reader returns the graph at the time of the call", %{empty_call_graph: call_graph} do
      graph = get_graph(call_graph)

      assert with_shared_graph(call_graph, fn read_graph -> read_graph.() end) == graph
    end

    test "edits made after the call are not seen", %{empty_call_graph: call_graph} do
      graph = get_graph(call_graph)

      with_shared_graph(call_graph, fn read_graph ->
        add_edge(call_graph, :vertex_2, :vertex_3)

        assert read_graph.() == graph
        assert get_graph(call_graph) != graph
      end)
    end

    test "every process reads the same graph", %{empty_call_graph: call_graph} do
      with_shared_graph(call_graph, fn read_graph ->
        task = Task.async(fn -> read_graph.() end)

        assert Task.await(task) == read_graph.()
      end)
    end

    test "releases the graph when the function returns", %{empty_call_graph: call_graph} do
      graph = get_graph(call_graph)

      key =
        with_shared_graph(call_graph, fn _read_graph ->
          shared_graph_key(graph)
        end)

      assert {CallGraph, _ref} = key
      assert :persistent_term.get(key, :released) == :released
    end

    test "releases the graph when the function raises", %{empty_call_graph: call_graph} do
      graph = get_graph(call_graph)

      assert_raise RuntimeError, "boom", fn ->
        with_shared_graph(call_graph, fn _read_graph ->
          Process.put(:shared_graph_key, shared_graph_key(graph))
          raise "boom"
        end)
      end

      key = Process.get(:shared_graph_key)

      assert {CallGraph, _ref} = key
      assert :persistent_term.get(key, :released) == :released
    end

    test "returns what the function returns", %{empty_call_graph: call_graph} do
      assert with_shared_graph(call_graph, fn _read_graph -> :result end) == :result
    end
  end

  test "with_shared_graph/3", %{empty_call_graph: call_graph} do
    graph = get_graph(call_graph)
    change_graph = &Digraph.add_edge(&1, :vertex_1, :vertex_2)

    assert with_shared_graph(call_graph, change_graph, fn read_graph -> read_graph.() end) ==
             change_graph.(graph)

    assert get_graph(call_graph) == graph
  end

  # Consistency tests verifying that the Elixir IR patterns
  # assumed by the call graph still hold. If these fail after an
  # Elixir upgrade, the corresponding call graph code needs updating.
  describe "Elixir IR pattern assumptions" do
    defp find_fun_defs(ir_plt, module, name, arity) do
      %IR.ModuleDefinition{body: %IR.Block{expressions: expressions}} =
        PLT.get!(ir_plt, module)

      Enum.filter(expressions, &match?(%IR.FunctionDefinition{name: ^name, arity: ^arity}, &1))
    end

    # EEP-54 formatter resolution assumption: a raise site passing a literal
    # error_info option compiles to a keyword list of tuples whose error_info
    # value is a map with literal atom keys and values.
    test ":erlang.error/3 with a literal error_info option compiles to the IR shape the formatter resolution matches" do
      code =
        ~s/:erlang.error(:badarg, [:a], error_info: %{module: MyFormatter, function: :my_format_error})/

      assert IR.for_code(code, %Context{}) == %IR.RemoteFunctionCall{
               line: 1,
               module: %IR.AtomType{value: :erlang},
               function: :error,
               args: [
                 %IR.AtomType{value: :badarg},
                 %IR.ListType{data: [%IR.AtomType{value: :a}]},
                 %IR.ListType{
                   data: [
                     %IR.TupleType{
                       data: [
                         %IR.AtomType{value: :error_info},
                         %IR.MapType{
                           data: [
                             {%IR.AtomType{value: :module}, %IR.AtomType{value: MyFormatter}},
                             {%IR.AtomType{value: :function},
                              %IR.AtomType{value: :my_format_error}}
                           ]
                         }
                       ]
                     }
                   ]
                 }
               ]
             }
    end

    # Dynamic dispatch assumption: Date.day_of_era/1 extracts calendar from the struct
    # and calls `calendar.day_of_era(year, month, day)`.
    #
    # Original source:
    #   def day_of_era(%{calendar: calendar, year: year, month: month, day: day}) do
    #     calendar.day_of_era(year, month, day)
    #   end
    test "Date.day_of_era/1 dynamically dispatches calendar.day_of_era/3",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, Date, :day_of_era, 1)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [
                   %IR.MapType{
                     data: [
                       {%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}},
                       {%IR.AtomType{value: :year}, _year},
                       {%IR.AtomType{value: :month}, _month},
                       {%IR.AtomType{value: :day}, _day}
                     ]
                   }
                 ],
                 body: %IR.Block{
                   expressions: [
                     %IR.RemoteFunctionCall{
                       module: %IR.Variable{name: :calendar},
                       function: :day_of_era,
                       args: [_year_arg, _month_arg, _day_arg]
                     }
                   ]
                 }
               }
             } = fun_def
    end

    # Dynamic dispatch assumption: Date.day_of_week/2 extracts calendar from the struct
    # and calls `calendar.day_of_week(year, month, day, starting_on)`.
    #
    # Original source:
    #   def day_of_week(%{calendar: calendar, year: year, month: month, day: day}, starting_on) do
    #     {day_of_week, _first, _last} = calendar.day_of_week(year, month, day, starting_on)
    #     day_of_week
    #   end
    test "Date.day_of_week/2 dynamically dispatches calendar.day_of_week/4",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, Date, :day_of_week, 2)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [
                   %IR.MapType{
                     data: [
                       {%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}},
                       {%IR.AtomType{value: :year}, _year},
                       {%IR.AtomType{value: :month}, _month},
                       {%IR.AtomType{value: :day}, _day}
                     ]
                   },
                   _starting_on
                 ],
                 body: %IR.Block{
                   expressions: [
                     %IR.MatchOperator{
                       right: %IR.RemoteFunctionCall{
                         module: %IR.Variable{name: :calendar},
                         function: :day_of_week,
                         args: [_year_arg, _month_arg, _day_arg, _starting_on_arg]
                       }
                     },
                     _result
                   ]
                 }
               }
             } = fun_def
    end

    # Dynamic dispatch assumption: Date.day_of_year/1 extracts calendar from the struct
    # and calls `calendar.day_of_year(year, month, day)`.
    #
    # Original source:
    #   def day_of_year(%{calendar: calendar, year: year, month: month, day: day}) do
    #     calendar.day_of_year(year, month, day)
    #   end
    test "Date.day_of_year/1 dynamically dispatches calendar.day_of_year/3",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, Date, :day_of_year, 1)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [
                   %IR.MapType{
                     data: [
                       {%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}},
                       {%IR.AtomType{value: :year}, _year},
                       {%IR.AtomType{value: :month}, _month},
                       {%IR.AtomType{value: :day}, _day}
                     ]
                   }
                 ],
                 body: %IR.Block{
                   expressions: [
                     %IR.RemoteFunctionCall{
                       module: %IR.Variable{name: :calendar},
                       function: :day_of_year,
                       args: [_year_arg, _month_arg, _day_arg]
                     }
                   ]
                 }
               }
             } = fun_def
    end

    # Dynamic dispatch assumption: Date.days_in_month/1 extracts calendar from the struct
    # and calls `calendar.days_in_month(year, month)`.
    #
    # Original source:
    #   def days_in_month(%{calendar: calendar, year: year, month: month}) do
    #     calendar.days_in_month(year, month)
    #   end
    test "Date.days_in_month/1 dynamically dispatches calendar.days_in_month/2",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, Date, :days_in_month, 1)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [
                   %IR.MapType{
                     data: [
                       {%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}},
                       {%IR.AtomType{value: :year}, _year},
                       {%IR.AtomType{value: :month}, _month}
                     ]
                   }
                 ],
                 body: %IR.Block{
                   expressions: [
                     %IR.RemoteFunctionCall{
                       module: %IR.Variable{name: :calendar},
                       function: :days_in_month,
                       args: [_year_arg, _month_arg]
                     }
                   ]
                 }
               }
             } = fun_def
    end

    # Dynamic dispatch assumption: Date.leap_year?/1 extracts calendar from the struct
    # and calls `calendar.leap_year?(year)`.
    #
    # Original source:
    #   def leap_year?(%{calendar: calendar, year: year}) do
    #     calendar.leap_year?(year)
    #   end
    test "Date.leap_year?/1 dynamically dispatches calendar.leap_year?/1",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, Date, :leap_year?, 1)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [
                   %IR.MapType{
                     data: [
                       {%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}},
                       {%IR.AtomType{value: :year}, _year}
                     ]
                   }
                 ],
                 body: %IR.Block{
                   expressions: [
                     %IR.RemoteFunctionCall{
                       module: %IR.Variable{name: :calendar},
                       function: :leap_year?,
                       args: [_year_arg]
                     }
                   ]
                 }
               }
             } = fun_def
    end

    # Dynamic dispatch assumption: Date.months_in_year/1 extracts calendar from the struct
    # and calls `calendar.months_in_year(year)`.
    #
    # Original source:
    #   def months_in_year(%{calendar: calendar, year: year}) do
    #     calendar.months_in_year(year)
    #   end
    test "Date.months_in_year/1 dynamically dispatches calendar.months_in_year/1",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, Date, :months_in_year, 1)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [
                   %IR.MapType{
                     data: [
                       {%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}},
                       {%IR.AtomType{value: :year}, _year}
                     ]
                   }
                 ],
                 body: %IR.Block{
                   expressions: [
                     %IR.RemoteFunctionCall{
                       module: %IR.Variable{name: :calendar},
                       function: :months_in_year,
                       args: [_year_arg]
                     }
                   ]
                 }
               }
             } = fun_def
    end

    # Default param assumption: Date.new/3 is the generated clause that fills in the
    # Calendar.ISO default and calls Date.new/4. The Calendar.ISO atom appears in the body
    # as data (not a dispatch target).
    #
    # Generated from: def new(year, month, day, calendar \\ Calendar.ISO)
    #
    # Expanded:
    #   def new(x0, x1, x2), do: new(x0, x1, x2, Calendar.ISO)
    test "Date.new/3 fills in Calendar.ISO default and calls Date.new/4",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, Date, :new, 3)

      # The clause and the call in its body point into Elixir's own source, so
      # their lines depend on the Elixir version - neutralize them before the
      # exact comparison.
      [call] = fun_def.clause.body.expressions
      body = %{fun_def.clause.body | expressions: [%{call | line: nil}]}
      fun_def = %{fun_def | clause: %{fun_def.clause | line: nil, body: body}}

      assert fun_def == %IR.FunctionDefinition{
               name: :new,
               arity: 3,
               visibility: :public,
               clause: %IR.FunctionClause{
                 params: [
                   %IR.Variable{name: :x0, version: 0},
                   %IR.Variable{name: :x1, version: 1},
                   %IR.Variable{name: :x2, version: 2}
                 ],
                 guards: [],
                 body: %IR.Block{
                   expressions: [
                     %IR.LocalFunctionCall{
                       function: :new,
                       args: [
                         %IR.Variable{name: :x0, version: 0},
                         %IR.Variable{name: :x1, version: 1},
                         %IR.Variable{name: :x2, version: 2},
                         %IR.AtomType{value: Calendar.ISO}
                       ]
                     }
                   ]
                 },
                 blame: %{params: ["x0", "x1", "x2"], guards: []}
               }
             }
    end

    # Dynamic dispatch assumption: Date.new/4 has `calendar \\ Calendar.ISO` and calls
    # `calendar.valid_date?(year, month, day)` where calendar is a variable, not a literal
    # module atom. This call can't be discovered from static IR analysis, so we add a
    # manual edge in @dynamic_dispatch_edges.
    #
    # Original source:
    #   def new(year, month, day, calendar \\ Calendar.ISO) do
    #     if calendar.valid_date?(year, month, day) do
    #       {:ok, %Date{year: year, month: month, day: day, calendar: calendar}}
    #     else
    #       {:error, :invalid_date}
    #     end
    #   end
    test "Date.new/4 dynamically dispatches calendar.valid_date?/3",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, Date, :new, 4)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [_year, _month, _day, %IR.Variable{name: :calendar}],
                 body: %IR.Block{
                   expressions: [
                     %IR.Case{
                       condition: %IR.RemoteFunctionCall{
                         module: %IR.Variable{name: :calendar},
                         function: :valid_date?,
                         args: [_year_arg, _month_arg, _day_arg]
                       }
                     }
                   ]
                 }
               }
             } = fun_def
    end

    # Dynamic dispatch assumption: Date.quarter_of_year/1 extracts calendar from the struct
    # and calls `calendar.quarter_of_year(year, month, day)`.
    #
    # Original source:
    #   def quarter_of_year(%{calendar: calendar, year: year, month: month, day: day}) do
    #     calendar.quarter_of_year(year, month, day)
    #   end
    test "Date.quarter_of_year/1 dynamically dispatches calendar.quarter_of_year/3",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, Date, :quarter_of_year, 1)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [
                   %IR.MapType{
                     data: [
                       {%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}},
                       {%IR.AtomType{value: :year}, _year},
                       {%IR.AtomType{value: :month}, _month},
                       {%IR.AtomType{value: :day}, _day}
                     ]
                   }
                 ],
                 body: %IR.Block{
                   expressions: [
                     %IR.RemoteFunctionCall{
                       module: %IR.Variable{name: :calendar},
                       function: :quarter_of_year,
                       args: [_year_arg, _month_arg, _day_arg]
                     }
                   ]
                 }
               }
             } = fun_def
    end

    # Dynamic dispatch assumption: Date.shift/2 extracts calendar from the struct
    # and calls `calendar.shift_date(year, month, day, duration)`.
    # Date.shift/2 was added in Elixir 1.17.0.
    #
    # Original source:
    #   def shift(%{calendar: calendar} = date, duration) do
    #     %{year: year, month: month, day: day} = date
    #     {year, month, day} = calendar.shift_date(year, month, day, __duration__!(duration))
    #     %Date{calendar: calendar, year: year, month: month, day: day}
    #   end
    if Version.match?(System.version(), ">= 1.17.0") do
      test "Date.shift/2 dynamically dispatches calendar.shift_date/4",
           %{ir_plt: ir_plt} do
        assert [fun_def] = find_fun_defs(ir_plt, Date, :shift, 2)

        assert %IR.FunctionDefinition{
                 clause: %IR.FunctionClause{
                   params: [
                     %IR.MatchOperator{
                       left: %IR.MapType{
                         data: [{%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}}]
                       }
                     },
                     _duration
                   ],
                   body: %IR.Block{
                     expressions: [
                       _destructure,
                       %IR.MatchOperator{
                         right: %IR.RemoteFunctionCall{
                           module: %IR.Variable{name: :calendar},
                           function: :shift_date,
                           args: [_year, _month, _day, _duration_arg]
                         }
                       },
                       _result
                     ]
                   }
                 }
               } = fun_def
      end
    end

    # Dynamic dispatch assumption: Date.to_string/1 extracts calendar from the struct
    # and calls `calendar.date_to_string(year, month, day)`.
    #
    # Original source:
    #   def to_string(%{calendar: calendar, year: year, month: month, day: day}) do
    #     calendar.date_to_string(year, month, day)
    #   end
    test "Date.to_string/1 dynamically dispatches calendar.date_to_string/3",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, Date, :to_string, 1)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [
                   %IR.MapType{
                     data: [
                       {%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}},
                       {%IR.AtomType{value: :year}, _year},
                       {%IR.AtomType{value: :month}, _month},
                       {%IR.AtomType{value: :day}, _day}
                     ]
                   }
                 ],
                 body: %IR.Block{
                   expressions: [
                     %IR.RemoteFunctionCall{
                       module: %IR.Variable{name: :calendar},
                       function: :date_to_string,
                       args: [_year_arg, _month_arg, _day_arg]
                     }
                   ]
                 }
               }
             } = fun_def
    end

    # Dynamic dispatch assumption: Date.year_of_era/1 extracts calendar from the struct
    # and calls `calendar.year_of_era(year, month, day)`.
    #
    # Original source (Elixir >= 1.18):
    #   def year_of_era(%{calendar: calendar, year: year, month: month, day: day}) do
    #     calendar.year_of_era(year, month, day)
    #   end
    #
    # Original source (Elixir < 1.18):
    #   def year_of_era(%{calendar: calendar, year: year, month: month, day: day}) do
    #     if function_exported?(calendar, :year_of_era, 3) do
    #       calendar.year_of_era(year, month, day)
    #     else
    #       calendar.year_of_era(year)
    #     end
    #   end
    test "Date.year_of_era/1 dynamically dispatches calendar.year_of_era/3",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, Date, :year_of_era, 1)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [
                   %IR.MapType{
                     data: [
                       {%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}},
                       {%IR.AtomType{value: :year}, _year},
                       {%IR.AtomType{value: :month}, _month},
                       {%IR.AtomType{value: :day}, _day}
                     ]
                   }
                 ]
               }
             } = fun_def

      if Version.match?(System.version(), ">= 1.18.0") do
        assert %IR.FunctionDefinition{
                 clause: %IR.FunctionClause{
                   body: %IR.Block{
                     expressions: [
                       %IR.RemoteFunctionCall{
                         module: %IR.Variable{name: :calendar},
                         function: :year_of_era,
                         args: [_year_arg, _month_arg, _day_arg]
                       }
                     ]
                   }
                 }
               } = fun_def
      else
        assert %IR.FunctionDefinition{
                 clause: %IR.FunctionClause{
                   body: %IR.Block{
                     expressions: [
                       %IR.Case{
                         condition: %IR.RemoteFunctionCall{
                           function: :function_exported,
                           args: [
                             %IR.Variable{name: :calendar},
                             %IR.AtomType{value: :year_of_era},
                             %IR.IntegerType{value: 3}
                           ]
                         }
                       }
                     ]
                   }
                 }
               } = fun_def
      end
    end

    # Dynamic dispatch assumption: DateTime.from_gregorian_seconds/3 receives calendar
    # as a parameter (default Calendar.ISO) and calls
    # `calendar.naive_datetime_from_iso_days(iso_days)`.
    #
    # Original source:
    #   def from_gregorian_seconds(seconds, {microsecond, precision} \\ {0, 0},
    #         calendar \\ Calendar.ISO) when is_integer(seconds) do
    #     iso_days = Calendar.ISO.gregorian_seconds_to_iso_days(seconds, microsecond)
    #     {year, month, day, hour, minute, second, {microsecond, _}} =
    #       calendar.naive_datetime_from_iso_days(iso_days)
    #     ...
    #   end
    test "DateTime.from_gregorian_seconds/3 dynamically dispatches calendar.naive_datetime_from_iso_days/1",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, DateTime, :from_gregorian_seconds, 3)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [_seconds, _microsecond, %IR.Variable{name: :calendar}],
                 body: %IR.Block{
                   expressions: [
                     _iso_days_assignment,
                     %IR.MatchOperator{
                       right: %IR.RemoteFunctionCall{
                         module: %IR.Variable{name: :calendar},
                         function: :naive_datetime_from_iso_days,
                         args: [_iso_days]
                       }
                     }
                     | _rest
                   ]
                 }
               }
             } = fun_def
    end

    # Dynamic dispatch assumption: DateTime.from_iso_days/4 (private) receives calendar
    # as a parameter and calls `calendar.naive_datetime_from_iso_days(iso_days)`.
    #
    # Original source:
    #   defp from_iso_days(iso_days, datetime, calendar, precision) do
    #     %{time_zone: time_zone, zone_abbr: zone_abbr, utc_offset: utc_offset,
    #       std_offset: std_offset} = datetime
    #     {year, month, day, hour, minute, second, {microsecond, _}} =
    #       calendar.naive_datetime_from_iso_days(iso_days)
    #     ...
    #   end
    test "DateTime.from_iso_days/4 dynamically dispatches calendar.naive_datetime_from_iso_days/1",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, DateTime, :from_iso_days, 4)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [_iso_days, _datetime, %IR.Variable{name: :calendar}, _precision],
                 body: %IR.Block{
                   expressions: [
                     _datetime_destructure,
                     %IR.MatchOperator{
                       right: %IR.RemoteFunctionCall{
                         module: %IR.Variable{name: :calendar},
                         function: :naive_datetime_from_iso_days,
                         args: [_iso_days_arg]
                       }
                     }
                     | _rest
                   ]
                 }
               }
             } = fun_def
    end

    # Dynamic dispatch assumption: DateTime.shift/3 extracts calendar from the struct and
    # calls `calendar.shift_naive_datetime(...)` (both clauses) and
    # `calendar.naive_datetime_to_iso_days(...)` (non-UTC clause).
    # DateTime.shift/3 was added in Elixir 1.17.0.
    #
    # Original source (UTC clause):
    #   def shift(%{calendar: calendar, time_zone: "Etc/UTC"} = datetime, duration, _) do
    #     ...
    #     {year, month, day, hour, minute, second, microsecond} =
    #       calendar.shift_naive_datetime(year, month, day, hour, minute, second,
    #         microsecond, __duration__!(duration))
    #     ...
    #   end
    #
    # Original source (non-UTC clause):
    #   def shift(%{calendar: calendar} = datetime, duration, time_zone_database) do
    #     ...
    #     {year, month, day, hour, minute, second, {_, precision} = microsecond} =
    #       calendar.shift_naive_datetime(...)
    #     result =
    #       calendar.naive_datetime_to_iso_days(year, month, day, hour, minute, second, microsecond)
    #       |> ...
    #   end
    if Version.match?(System.version(), ">= 1.17.0") do
      test "DateTime.shift/3 dynamically dispatches calendar.shift_naive_datetime/8 and calendar.naive_datetime_to_iso_days/7",
           %{ir_plt: ir_plt} do
        fun_defs = find_fun_defs(ir_plt, DateTime, :shift, 3)
        assert [utc_clause, non_utc_clause] = fun_defs

        # UTC clause: calendar.shift_naive_datetime(...)
        assert %IR.FunctionDefinition{
                 clause: %IR.FunctionClause{
                   body: %IR.Block{
                     expressions: [
                       _destructure,
                       %IR.MatchOperator{
                         right: %IR.RemoteFunctionCall{
                           module: %IR.Variable{name: :calendar},
                           function: :shift_naive_datetime,
                           args: [
                             _year,
                             _month,
                             _day,
                             _hour,
                             _minute,
                             _second,
                             _microsecond,
                             _duration
                           ]
                         }
                       }
                       | _rest
                     ]
                   }
                 }
               } = utc_clause

        # Non-UTC clause: calendar.shift_naive_datetime(...) and
        # calendar.naive_datetime_to_iso_days(...) piped through apply_tz_offset
        assert %IR.FunctionDefinition{
                 clause: %IR.FunctionClause{
                   body: %IR.Block{
                     expressions: [
                       _destructure2,
                       %IR.MatchOperator{
                         right: %IR.RemoteFunctionCall{
                           module: %IR.Variable{name: :calendar},
                           function: :shift_naive_datetime,
                           args: [
                             _year2,
                             _month2,
                             _day2,
                             _hour2,
                             _minute2,
                             _second2,
                             _microsecond2,
                             _duration2
                           ]
                         }
                       },
                       %IR.MatchOperator{
                         right: %IR.LocalFunctionCall{
                           function: :shift_zone_for_iso_days_utc,
                           args: [
                             %IR.LocalFunctionCall{
                               function: :apply_tz_offset,
                               args: [
                                 %IR.RemoteFunctionCall{
                                   module: %IR.Variable{name: :calendar},
                                   function: :naive_datetime_to_iso_days,
                                   args: [
                                     _year3,
                                     _month3,
                                     _day3,
                                     _hour3,
                                     _minute3,
                                     _second3,
                                     _microsecond3
                                   ]
                                 },
                                 _offset
                               ]
                             }
                             | _shift_zone_args
                           ]
                         }
                       }
                       | _rest2
                     ]
                   }
                 }
               } = non_utc_clause
      end
    end

    # Dynamic dispatch assumption: DateTime.shift_by_offset/2 (private) extracts calendar
    # from the struct and calls `calendar.naive_datetime_from_iso_days(iso_days)`.
    #
    # Original source:
    #   defp shift_by_offset(%{calendar: calendar} = datetime, offset) do
    #     total_offset = datetime.utc_offset + datetime.std_offset
    #     datetime
    #     |> to_iso_days()
    #     |> Calendar.ISO.add_day_fraction_to_iso_days(offset - total_offset, 86400)
    #     |> calendar.naive_datetime_from_iso_days()
    #   end
    test "DateTime.shift_by_offset/2 dynamically dispatches calendar.naive_datetime_from_iso_days/1",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, DateTime, :shift_by_offset, 2)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [
                   %IR.MatchOperator{
                     left: %IR.MapType{
                       data: [{%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}}]
                     }
                   },
                   _offset
                 ],
                 body: %IR.Block{
                   expressions: [
                     _total_offset,
                     %IR.RemoteFunctionCall{
                       module: %IR.Variable{name: :calendar},
                       function: :naive_datetime_from_iso_days,
                       args: [_iso_days]
                     }
                   ]
                 }
               }
             } = fun_def
    end

    # Dynamic dispatch assumption: DateTime.shift_zone_for_iso_days_utc/5 (private) receives
    # calendar as a parameter and calls `calendar.naive_datetime_from_iso_days(iso_days)`
    # inside the :ok clause of a case on time_zone_db.time_zone_period_from_utc_iso_days/2.
    #
    # Original source:
    #   defp shift_zone_for_iso_days_utc(iso_days_utc, calendar, precision, time_zone, time_zone_db) do
    #     case time_zone_db.time_zone_period_from_utc_iso_days(iso_days_utc, time_zone) do
    #       {:ok, %{std_offset: std_offset, utc_offset: utc_offset, zone_abbr: zone_abbr}} ->
    #         {year, month, day, hour, minute, second, {microsecond_without_precision, _}} =
    #           iso_days_utc
    #           |> apply_tz_offset(-(utc_offset + std_offset))
    #           |> calendar.naive_datetime_from_iso_days()
    #         ...
    #     end
    #   end
    test "DateTime.shift_zone_for_iso_days_utc/5 dynamically dispatches calendar.naive_datetime_from_iso_days/1",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, DateTime, :shift_zone_for_iso_days_utc, 5)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [
                   _iso_days_utc,
                   %IR.Variable{name: :calendar},
                   _precision,
                   _time_zone,
                   _time_zone_db
                 ],
                 body: %IR.Block{
                   expressions: [
                     %IR.Case{
                       clauses: [
                         %IR.Clause{
                           body: %IR.Block{
                             expressions: [
                               %IR.MatchOperator{
                                 right: %IR.RemoteFunctionCall{
                                   module: %IR.Variable{name: :calendar},
                                   function: :naive_datetime_from_iso_days,
                                   args: [_iso_days_arg]
                                 }
                               }
                               | _rest
                             ]
                           }
                         }
                         | _other_clauses
                       ]
                     }
                   ]
                 }
               }
             } = fun_def
    end

    # Dynamic dispatch assumption: DateTime.to_iso_days/1 (private) extracts calendar
    # from the struct and calls `calendar.naive_datetime_to_iso_days(year, month, day,
    # hour, minute, second, microsecond)`.
    #
    # Original source:
    #   defp to_iso_days(%{calendar: calendar, year: year, month: month, day: day,
    #          hour: hour, minute: minute, second: second, microsecond: microsecond}) do
    #     calendar.naive_datetime_to_iso_days(year, month, day, hour, minute, second, microsecond)
    #   end
    test "DateTime.to_iso_days/1 dynamically dispatches calendar.naive_datetime_to_iso_days/7",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, DateTime, :to_iso_days, 1)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [
                   %IR.MapType{
                     data: [
                       {%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}},
                       {%IR.AtomType{value: :year}, _year},
                       {%IR.AtomType{value: :month}, _month},
                       {%IR.AtomType{value: :day}, _day},
                       {%IR.AtomType{value: :hour}, _hour},
                       {%IR.AtomType{value: :minute}, _minute},
                       {%IR.AtomType{value: :second}, _second},
                       {%IR.AtomType{value: :microsecond}, _microsecond}
                     ]
                   }
                 ],
                 body: %IR.Block{
                   expressions: [
                     %IR.RemoteFunctionCall{
                       module: %IR.Variable{name: :calendar},
                       function: :naive_datetime_to_iso_days,
                       args: [
                         _year_arg,
                         _month_arg,
                         _day_arg,
                         _hour_arg,
                         _minute_arg,
                         _second_arg,
                         _microsecond_arg
                       ]
                     }
                   ]
                 }
               }
             } = fun_def
    end

    # Dynamic dispatch assumption: DateTime.to_string/1 extracts calendar from the struct
    # and calls `calendar.datetime_to_string(year, month, day, hour, minute, second,
    # microsecond, time_zone, zone_abbr, utc_offset, std_offset)`.
    #
    # Original source:
    #   def to_string(%{calendar: calendar} = datetime) do
    #     %{year: year, month: month, day: day, hour: hour, minute: minute,
    #       second: second, microsecond: microsecond, time_zone: time_zone,
    #       zone_abbr: zone_abbr, utc_offset: utc_offset, std_offset: std_offset} = datetime
    #     calendar.datetime_to_string(year, month, day, hour, minute, second,
    #       microsecond, time_zone, zone_abbr, utc_offset, std_offset)
    #   end
    test "DateTime.to_string/1 dynamically dispatches calendar.datetime_to_string/11",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, DateTime, :to_string, 1)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [
                   %IR.MatchOperator{
                     left: %IR.MapType{
                       data: [{%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}}]
                     }
                   }
                 ],
                 body: %IR.Block{
                   expressions: [
                     _destructure,
                     %IR.RemoteFunctionCall{
                       module: %IR.Variable{name: :calendar},
                       function: :datetime_to_string,
                       args: [
                         _year,
                         _month,
                         _day,
                         _hour,
                         _minute,
                         _second,
                         _microsecond,
                         _time_zone,
                         _zone_abbr,
                         _utc_offset,
                         _std_offset
                       ]
                     }
                   ]
                 }
               }
             } = fun_def
    end

    # Dynamic dispatch assumption: Inspect.Date.inspect/2 extracts calendar from the struct
    # and calls `calendar.date_to_string(year, month, day)`. Calendar.ISO dates with normal
    # years reach this clause in all Elixir versions:
    # - Elixir >= 1.18: guard `when calendar != Calendar.ISO or year in -9999..9999`
    # - Elixir 1.17: guard `when year in -9999..9999`
    # - Elixir < 1.17: no guard (single clause handles all dates)
    #
    # Original source (Elixir >= 1.18):
    #   def inspect(%{calendar: calendar, year: year, month: month, day: day}, _)
    #       when calendar != Calendar.ISO or year in -9999..9999 do
    #     "~D[" <> calendar.date_to_string(year, month, day) <> suffix(calendar) <> "]"
    #   end
    #
    # Original source (Elixir 1.17):
    #   def inspect(%{calendar: calendar, year: year, month: month, day: day}, _)
    #       when year in -9999..9999 do
    #     "~D[" <> calendar.date_to_string(year, month, day) <> suffix(calendar) <> "]"
    #   end
    #
    # Original source (Elixir < 1.17):
    #   def inspect(%{calendar: calendar, year: year, month: month, day: day}, _) do
    #     "~D[" <> calendar.date_to_string(year, month, day) <> suffix(calendar) <> "]"
    #   end
    test "Inspect.Date.inspect/2 dynamically dispatches calendar.date_to_string/3",
         %{ir_plt: ir_plt} do
      fun_defs = find_fun_defs(ir_plt, Inspect.Date, :inspect, 2)
      assert [first_clause | _rest] = fun_defs

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [
                   %IR.MapType{
                     data: [
                       {%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}},
                       {%IR.AtomType{value: :year}, _year},
                       {%IR.AtomType{value: :month}, _month},
                       {%IR.AtomType{value: :day}, _day}
                     ]
                   },
                   _opts
                 ],
                 body: %IR.Block{
                   expressions: [
                     %IR.BitstringType{
                       segments: [
                         _prefix,
                         %IR.BitstringSegment{
                           value: %IR.RemoteFunctionCall{
                             module: %IR.Variable{name: :calendar},
                             function: :date_to_string,
                             args: [_year_arg, _month_arg, _day_arg]
                           }
                         },
                         _suffix,
                         _closing
                       ]
                     }
                   ]
                 }
               }
             } = first_clause

      cond do
        Version.match?(System.version(), ">= 1.18.0") ->
          assert [
                   %IR.RemoteFunctionCall{
                     function: :orelse,
                     args: [
                       %IR.RemoteFunctionCall{
                         function: :"/=",
                         args: [%IR.Variable{name: :calendar}, %IR.AtomType{value: Calendar.ISO}]
                       },
                       _year_range_check
                     ]
                   }
                 ] = first_clause.clause.guards

        Version.match?(System.version(), ">= 1.17.0") ->
          assert [
                   %IR.RemoteFunctionCall{
                     function: :andalso,
                     args: [
                       %IR.RemoteFunctionCall{
                         function: :is_integer,
                         args: [%IR.Variable{name: :year}]
                       },
                       _year_range_check
                     ]
                   }
                 ] = first_clause.clause.guards

        true ->
          assert [] = first_clause.clause.guards
      end
    end

    # Dynamic dispatch assumption: Inspect.DateTime.inspect/2 destructures calendar from
    # the struct in the body and calls `calendar.datetime_to_string(year, month, day, hour,
    # minute, second, microsecond, time_zone, zone_abbr, utc_offset, std_offset)`.
    #
    # Original source:
    #   def inspect(datetime, _) do
    #     %{year: year, month: month, day: day, hour: hour, minute: minute,
    #       second: second, microsecond: microsecond, time_zone: time_zone,
    #       zone_abbr: zone_abbr, utc_offset: utc_offset, std_offset: std_offset,
    #       calendar: calendar} = datetime
    #     formatted = calendar.datetime_to_string(year, month, day, hour, minute,
    #       second, microsecond, time_zone, zone_abbr, utc_offset, std_offset)
    #     ...
    #   end
    test "Inspect.DateTime.inspect/2 dynamically dispatches calendar.datetime_to_string/11",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, Inspect.DateTime, :inspect, 2)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [%IR.Variable{name: :datetime}, _opts],
                 body: %IR.Block{
                   expressions: [
                     %IR.MatchOperator{
                       left: %IR.MapType{
                         data: [
                           {%IR.AtomType{value: :year}, _year},
                           {%IR.AtomType{value: :month}, _month},
                           {%IR.AtomType{value: :day}, _day},
                           {%IR.AtomType{value: :hour}, _hour},
                           {%IR.AtomType{value: :minute}, _minute},
                           {%IR.AtomType{value: :second}, _second},
                           {%IR.AtomType{value: :microsecond}, _microsecond},
                           {%IR.AtomType{value: :time_zone}, _time_zone},
                           {%IR.AtomType{value: :zone_abbr}, _zone_abbr},
                           {%IR.AtomType{value: :utc_offset}, _utc_offset},
                           {%IR.AtomType{value: :std_offset}, _std_offset},
                           {%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}}
                         ]
                       }
                     },
                     %IR.MatchOperator{
                       left: %IR.Variable{name: :formatted},
                       right: %IR.RemoteFunctionCall{
                         module: %IR.Variable{name: :calendar},
                         function: :datetime_to_string,
                         args: [
                           _year_arg,
                           _month_arg,
                           _day_arg,
                           _hour_arg,
                           _minute_arg,
                           _second_arg,
                           _microsecond_arg,
                           _time_zone_arg,
                           _zone_abbr_arg,
                           _utc_offset_arg,
                           _std_offset_arg
                         ]
                       }
                     }
                     | _rest
                   ]
                 }
               }
             } = fun_def
    end

    # Dynamic dispatch assumption: Inspect.NaiveDateTime.inspect/2 destructures calendar
    # from the struct in the body and calls `calendar.naive_datetime_to_string(...)`.
    # In Elixir >= 1.18 the call is guarded by `if calendar != Calendar.ISO or year in -9999..9999`;
    # in Elixir < 1.18 the call is unconditional. Calendar.ISO dates reach the dispatch in both.
    #
    # Original source (Elixir >= 1.18):
    #   def inspect(naive_datetime, _) do
    #     %{year: year, month: month, day: day, hour: hour, minute: minute,
    #       second: second, microsecond: microsecond, calendar: calendar} = naive_datetime
    #     if calendar != Calendar.ISO or year in -9999..9999 do
    #       formatted = calendar.naive_datetime_to_string(...)
    #       ...
    #
    # Original source (Elixir < 1.18):
    #   def inspect(naive_datetime, _) do
    #     %{...calendar: calendar} = naive_datetime
    #     formatted = calendar.naive_datetime_to_string(...)
    #     ...
    test "Inspect.NaiveDateTime.inspect/2 dynamically dispatches calendar.naive_datetime_to_string/7",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, Inspect.NaiveDateTime, :inspect, 2)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [%IR.Variable{name: :naive_datetime}, _opts],
                 body: %IR.Block{
                   expressions: [
                     %IR.MatchOperator{
                       left: %IR.MapType{
                         data: [
                           {%IR.AtomType{value: :year}, _year},
                           {%IR.AtomType{value: :month}, _month},
                           {%IR.AtomType{value: :day}, _day},
                           {%IR.AtomType{value: :hour}, _hour},
                           {%IR.AtomType{value: :minute}, _minute},
                           {%IR.AtomType{value: :second}, _second},
                           {%IR.AtomType{value: :microsecond}, _microsecond},
                           {%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}}
                         ]
                       }
                     }
                     | _rest
                   ]
                 }
               }
             } = fun_def

      # The dispatch `formatted = calendar.naive_datetime_to_string(...)` is in different
      # IR locations:
      # - Elixir >= 1.18: inside `if` true branch (compiled to nested Case)
      # - Elixir < 1.18: directly in body as second expression
      dispatch_expressions =
        if Version.match?(System.version(), ">= 1.18.0") do
          [_destructure, %IR.Case{clauses: [_false_clause, true_clause]}] =
            fun_def.clause.body.expressions

          assert %IR.Clause{match: %IR.AtomType{value: true}} = true_clause
          true_clause.body.expressions
        else
          [_destructure | rest] = fun_def.clause.body.expressions
          rest
        end

      assert [
               %IR.MatchOperator{
                 left: %IR.Variable{name: :formatted},
                 right: %IR.RemoteFunctionCall{
                   module: %IR.Variable{name: :calendar},
                   function: :naive_datetime_to_string,
                   args: [
                     _year_arg,
                     _month_arg,
                     _day_arg,
                     _hour_arg,
                     _minute_arg,
                     _second_arg,
                     _microsecond_arg
                   ]
                 }
               }
               | _rest_exprs
             ] = dispatch_expressions
    end

    # Dynamic dispatch assumption: Inspect.Time.inspect/2 destructures calendar from the
    # struct in the body and calls `calendar.time_to_string(hour, minute, second, microsecond)`.
    #
    # Original source:
    #   def inspect(time, _) do
    #     %{hour: hour, minute: minute, second: second,
    #       microsecond: microsecond, calendar: calendar} = time
    #     "~T[" <> calendar.time_to_string(hour, minute, second, microsecond) <>
    #       suffix(calendar) <> "]"
    #   end
    test "Inspect.Time.inspect/2 dynamically dispatches calendar.time_to_string/4",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, Inspect.Time, :inspect, 2)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [%IR.Variable{name: :time}, _opts],
                 body: %IR.Block{
                   expressions: [
                     %IR.MatchOperator{
                       left: %IR.MapType{
                         data: [
                           {%IR.AtomType{value: :hour}, _hour},
                           {%IR.AtomType{value: :minute}, _minute},
                           {%IR.AtomType{value: :second}, _second},
                           {%IR.AtomType{value: :microsecond}, _microsecond},
                           {%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}}
                         ]
                       }
                     },
                     %IR.BitstringType{
                       segments: [
                         _prefix,
                         %IR.BitstringSegment{
                           value: %IR.RemoteFunctionCall{
                             module: %IR.Variable{name: :calendar},
                             function: :time_to_string,
                             args: [_hour_arg, _minute_arg, _second_arg, _microsecond_arg]
                           }
                         },
                         _suffix,
                         _closing
                       ]
                     }
                   ]
                 }
               }
             } = fun_def
    end

    # Dynamic dispatch assumption: NaiveDateTime.beginning_of_day/1 extracts calendar from
    # the struct and calls `calendar.iso_days_to_beginning_of_day(iso_days)`.
    #
    # Original source:
    #   def beginning_of_day(%{calendar: calendar, microsecond: {_, precision}} = naive_datetime) do
    #     naive_datetime
    #     |> to_iso_days()
    #     |> calendar.iso_days_to_beginning_of_day()
    #     |> from_iso_days(calendar, precision)
    #   end
    test "NaiveDateTime.beginning_of_day/1 dynamically dispatches calendar.iso_days_to_beginning_of_day/1",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, NaiveDateTime, :beginning_of_day, 1)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [
                   %IR.MatchOperator{
                     left: %IR.MapType{
                       data: [
                         {%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}},
                         {%IR.AtomType{value: :microsecond}, _microsecond}
                       ]
                     }
                   }
                 ]
               }
             } = fun_def

      # The pipe chain compiles to:
      # from_iso_days(calendar.iso_days_to_beginning_of_day(to_iso_days(ndt)), calendar, precision)
      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 body: %IR.Block{
                   expressions: [
                     %IR.LocalFunctionCall{
                       function: :from_iso_days,
                       args: [
                         %IR.RemoteFunctionCall{
                           module: %IR.Variable{name: :calendar},
                           function: :iso_days_to_beginning_of_day,
                           args: [_iso_days]
                         },
                         %IR.Variable{name: :calendar},
                         _precision
                       ]
                     }
                   ]
                 }
               }
             } = fun_def
    end

    # Dynamic dispatch assumption: NaiveDateTime.end_of_day/1 extracts calendar from
    # the struct and calls `calendar.iso_days_to_end_of_day(iso_days)`.
    #
    # Original source:
    #   def end_of_day(%{calendar: calendar, microsecond: {_, precision}} = naive_datetime) do
    #     end_of_day =
    #       naive_datetime
    #       |> to_iso_days()
    #       |> calendar.iso_days_to_end_of_day()
    #       |> from_iso_days(calendar, precision)
    #     ...
    #   end
    test "NaiveDateTime.end_of_day/1 dynamically dispatches calendar.iso_days_to_end_of_day/1",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, NaiveDateTime, :end_of_day, 1)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [
                   %IR.MatchOperator{
                     left: %IR.MapType{
                       data: [
                         {%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}},
                         {%IR.AtomType{value: :microsecond}, _microsecond}
                       ]
                     }
                   }
                 ]
               }
             } = fun_def

      # The pipe chain compiles to:
      # from_iso_days(calendar.iso_days_to_end_of_day(to_iso_days(ndt)), calendar, precision)
      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 body: %IR.Block{
                   expressions: [
                     %IR.MatchOperator{
                       right: %IR.LocalFunctionCall{
                         function: :from_iso_days,
                         args: [
                           %IR.RemoteFunctionCall{
                             module: %IR.Variable{name: :calendar},
                             function: :iso_days_to_end_of_day,
                             args: [_iso_days]
                           },
                           %IR.Variable{name: :calendar},
                           _precision
                         ]
                       }
                     }
                     | _rest
                   ]
                 }
               }
             } = fun_def
    end

    # Dynamic dispatch assumption: NaiveDateTime.from_iso_days/3 (private) receives calendar
    # as a parameter and calls `calendar.naive_datetime_from_iso_days(iso_days)`.
    #
    # Original source:
    #   defp from_iso_days(iso_days, calendar, precision) do
    #     {year, month, day, hour, minute, second, {microsecond, _}} =
    #       calendar.naive_datetime_from_iso_days(iso_days)
    #     ...
    #   end
    test "NaiveDateTime.from_iso_days/3 dynamically dispatches calendar.naive_datetime_from_iso_days/1",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, NaiveDateTime, :from_iso_days, 3)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [_iso_days, %IR.Variable{name: :calendar}, _precision],
                 body: %IR.Block{
                   expressions: [
                     %IR.MatchOperator{
                       right: %IR.RemoteFunctionCall{
                         module: %IR.Variable{name: :calendar},
                         function: :naive_datetime_from_iso_days,
                         args: [_iso_days_arg]
                       }
                     }
                     | _rest
                   ]
                 }
               }
             } = fun_def
    end

    # Dynamic dispatch assumption: NaiveDateTime.new/8 receives calendar as a parameter
    # (default Calendar.ISO) and calls both `calendar.valid_date?(year, month, day)` and
    # `calendar.valid_time?(hour, minute, second, microsecond)`.
    #
    # Original source:
    #   def new(year, month, day, hour, minute, second, microsecond, calendar) do
    #     cond do
    #       not calendar.valid_date?(year, month, day) -> {:error, :invalid_date}
    #       not calendar.valid_time?(hour, minute, second, microsecond) -> {:error, :invalid_time}
    #       true -> ...
    #     end
    #   end
    test "NaiveDateTime.new/8 dynamically dispatches calendar.valid_date?/3 and calendar.valid_time?/4",
         %{ir_plt: ir_plt} do
      fun_defs = find_fun_defs(ir_plt, NaiveDateTime, :new, 8)
      assert [_clause_1, clause_2] = fun_defs

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [
                   _year,
                   _month,
                   _day,
                   _hour,
                   _minute,
                   _second,
                   _microsecond,
                   %IR.Variable{name: :calendar}
                 ],
                 body: %IR.Block{
                   expressions: [
                     %IR.Cond{
                       clauses: [
                         %IR.CondClause{
                           condition: %IR.RemoteFunctionCall{
                             module: %IR.AtomType{value: :erlang},
                             function: :not,
                             args: [
                               %IR.RemoteFunctionCall{
                                 module: %IR.Variable{name: :calendar},
                                 function: :valid_date?,
                                 args: [_year_arg, _month_arg, _day_arg]
                               }
                             ]
                           }
                         },
                         %IR.CondClause{
                           condition: %IR.RemoteFunctionCall{
                             module: %IR.AtomType{value: :erlang},
                             function: :not,
                             args: [
                               %IR.RemoteFunctionCall{
                                 module: %IR.Variable{name: :calendar},
                                 function: :valid_time?,
                                 args: [_hour_arg, _minute_arg, _second_arg, _microsecond_arg]
                               }
                             ]
                           }
                         },
                         _true_clause
                       ]
                     }
                   ]
                 }
               }
             } = clause_2
    end

    # Dynamic dispatch assumption: NaiveDateTime.shift/2 extracts calendar from the struct
    # and calls `calendar.shift_naive_datetime(year, month, day, hour, minute, second,
    # microsecond, duration)`. NaiveDateTime.shift/2 was added in Elixir 1.17.0.
    #
    # Original source:
    #   def shift(%{calendar: calendar} = naive_datetime, duration) do
    #     %{year: year, month: month, day: day, hour: hour, minute: minute,
    #       second: second, microsecond: microsecond} = naive_datetime
    #     {year, month, day, hour, minute, second, microsecond} =
    #       calendar.shift_naive_datetime(year, month, day, hour, minute, second,
    #         microsecond, __duration__!(duration))
    #     ...
    #   end
    if Version.match?(System.version(), ">= 1.17.0") do
      test "NaiveDateTime.shift/2 dynamically dispatches calendar.shift_naive_datetime/8",
           %{ir_plt: ir_plt} do
        assert [fun_def] = find_fun_defs(ir_plt, NaiveDateTime, :shift, 2)

        assert %IR.FunctionDefinition{
                 clause: %IR.FunctionClause{
                   params: [
                     %IR.MatchOperator{
                       left: %IR.MapType{
                         data: [{%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}}]
                       }
                     },
                     _duration
                   ],
                   body: %IR.Block{
                     expressions: [
                       _destructure,
                       %IR.MatchOperator{
                         right: %IR.RemoteFunctionCall{
                           module: %IR.Variable{name: :calendar},
                           function: :shift_naive_datetime,
                           args: [
                             _year,
                             _month,
                             _day,
                             _hour,
                             _minute,
                             _second,
                             _microsecond,
                             _duration_arg
                           ]
                         }
                       }
                       | _rest
                     ]
                   }
                 }
               } = fun_def
      end
    end

    # Dynamic dispatch assumption: NaiveDateTime.to_gregorian_seconds/1 extracts calendar
    # from the struct and calls `calendar.naive_datetime_to_iso_days(year, month, day,
    # hour, minute, second, microsecond)`.
    #
    # Original source:
    #   def to_gregorian_seconds(%{calendar: calendar, year: year, month: month, day: day,
    #         hour: hour, minute: minute, second: second,
    #         microsecond: {microsecond, precision}} = _naive_datetime) do
    #     {days, day_fraction} =
    #       calendar.naive_datetime_to_iso_days(year, month, day, hour, minute, second,
    #         {microsecond, precision})
    #     ...
    #   end
    #
    # Elixir 1.20 added the `= _naive_datetime` binding to the head, so the map pattern is
    # wrapped in a match; earlier versions expose the bare map pattern as the parameter.
    test "NaiveDateTime.to_gregorian_seconds/1 dynamically dispatches calendar.naive_datetime_to_iso_days/7",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, NaiveDateTime, :to_gregorian_seconds, 1)

      map_param =
        case fun_def.clause.params do
          [%IR.MatchOperator{left: %IR.MapType{} = map}] -> map
          [%IR.MapType{} = map] -> map
        end

      assert %IR.MapType{
               data: [
                 {%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}},
                 {%IR.AtomType{value: :year}, _year},
                 {%IR.AtomType{value: :month}, _month},
                 {%IR.AtomType{value: :day}, _day},
                 {%IR.AtomType{value: :hour}, _hour},
                 {%IR.AtomType{value: :minute}, _minute},
                 {%IR.AtomType{value: :second}, _second},
                 {%IR.AtomType{value: :microsecond}, _microsecond}
               ]
             } = map_param

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 body: %IR.Block{
                   expressions: [
                     %IR.MatchOperator{
                       right: %IR.RemoteFunctionCall{
                         module: %IR.Variable{name: :calendar},
                         function: :naive_datetime_to_iso_days,
                         args: [
                           _year_arg,
                           _month_arg,
                           _day_arg,
                           _hour_arg,
                           _minute_arg,
                           _second_arg,
                           _microsecond_arg
                         ]
                       }
                     }
                     | _rest
                   ]
                 }
               }
             } = fun_def
    end

    # Dynamic dispatch assumption: NaiveDateTime.to_iso_days/1 (private) extracts calendar
    # from the struct and calls `calendar.naive_datetime_to_iso_days(year, month, day,
    # hour, minute, second, microsecond)`.
    #
    # Original source:
    #   defp to_iso_days(%{calendar: calendar, year: year, month: month, day: day,
    #          hour: hour, minute: minute, second: second, microsecond: microsecond}) do
    #     calendar.naive_datetime_to_iso_days(year, month, day, hour, minute, second, microsecond)
    #   end
    # credo:disable-for-lines:32 Credo.Check.Design.DuplicatedCode
    test "NaiveDateTime.to_iso_days/1 dynamically dispatches calendar.naive_datetime_to_iso_days/7",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, NaiveDateTime, :to_iso_days, 1)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [
                   %IR.MapType{
                     data: [
                       {%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}},
                       {%IR.AtomType{value: :year}, _year},
                       {%IR.AtomType{value: :month}, _month},
                       {%IR.AtomType{value: :day}, _day},
                       {%IR.AtomType{value: :hour}, _hour},
                       {%IR.AtomType{value: :minute}, _minute},
                       {%IR.AtomType{value: :second}, _second},
                       {%IR.AtomType{value: :microsecond}, _microsecond}
                     ]
                   }
                 ],
                 body: %IR.Block{
                   expressions: [
                     %IR.RemoteFunctionCall{
                       module: %IR.Variable{name: :calendar},
                       function: :naive_datetime_to_iso_days,
                       args: [
                         _year_arg,
                         _month_arg,
                         _day_arg,
                         _hour_arg,
                         _minute_arg,
                         _second_arg,
                         _microsecond_arg
                       ]
                     }
                   ]
                 }
               }
             } = fun_def
    end

    # Dynamic dispatch assumption: NaiveDateTime.to_string/1 extracts calendar from the
    # struct and calls `calendar.naive_datetime_to_string(year, month, day, hour, minute,
    # second, microsecond)`.
    #
    # Original source:
    #   def to_string(%{calendar: calendar} = naive_datetime) do
    #     %{year: year, month: month, day: day, hour: hour, minute: minute,
    #       second: second, microsecond: microsecond} = naive_datetime
    #     calendar.naive_datetime_to_string(year, month, day, hour, minute, second, microsecond)
    #   end
    test "NaiveDateTime.to_string/1 dynamically dispatches calendar.naive_datetime_to_string/7",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, NaiveDateTime, :to_string, 1)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [
                   %IR.MatchOperator{
                     left: %IR.MapType{
                       data: [{%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}}]
                     }
                   }
                 ],
                 body: %IR.Block{
                   expressions: [
                     _destructure,
                     %IR.RemoteFunctionCall{
                       module: %IR.Variable{name: :calendar},
                       function: :naive_datetime_to_string,
                       args: [
                         _year,
                         _month,
                         _day,
                         _hour,
                         _minute,
                         _second,
                         _microsecond
                       ]
                     }
                   ]
                 }
               }
             } = fun_def
    end

    # Dynamic dispatch assumption: String.Chars.Date.to_string/1 extracts calendar from
    # the struct and calls `calendar.date_to_string(year, month, day)`.
    #
    # Original source:
    #   def to_string(%{calendar: calendar, year: year, month: month, day: day}) do
    #     calendar.date_to_string(year, month, day)
    #   end
    test "String.Chars.Date.to_string/1 dynamically dispatches calendar.date_to_string/3",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, String.Chars.Date, :to_string, 1)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [
                   %IR.MapType{
                     data: [
                       {%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}},
                       {%IR.AtomType{value: :year}, _year},
                       {%IR.AtomType{value: :month}, _month},
                       {%IR.AtomType{value: :day}, _day}
                     ]
                   }
                 ],
                 body: %IR.Block{
                   expressions: [
                     %IR.RemoteFunctionCall{
                       module: %IR.Variable{name: :calendar},
                       function: :date_to_string,
                       args: [_year_arg, _month_arg, _day_arg]
                     }
                   ]
                 }
               }
             } = fun_def
    end

    # Dynamic dispatch assumption: String.Chars.DateTime.to_string/1 destructures calendar
    # from the struct in the body and calls `calendar.datetime_to_string(year, month, day,
    # hour, minute, second, microsecond, time_zone, zone_abbr, utc_offset, std_offset)`.
    #
    # Original source:
    #   def to_string(datetime) do
    #     %{calendar: calendar, year: year, month: month, day: day, hour: hour,
    #       minute: minute, second: second, microsecond: microsecond, time_zone: time_zone,
    #       zone_abbr: zone_abbr, utc_offset: utc_offset, std_offset: std_offset} = datetime
    #     calendar.datetime_to_string(year, month, day, hour, minute, second,
    #       microsecond, time_zone, zone_abbr, utc_offset, std_offset)
    #   end
    test "String.Chars.DateTime.to_string/1 dynamically dispatches calendar.datetime_to_string/11",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, String.Chars.DateTime, :to_string, 1)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [%IR.Variable{name: :datetime}],
                 body: %IR.Block{
                   expressions: [
                     %IR.MatchOperator{
                       left: %IR.MapType{
                         data: [
                           {%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}},
                           {%IR.AtomType{value: :year}, _year},
                           {%IR.AtomType{value: :month}, _month},
                           {%IR.AtomType{value: :day}, _day},
                           {%IR.AtomType{value: :hour}, _hour},
                           {%IR.AtomType{value: :minute}, _minute},
                           {%IR.AtomType{value: :second}, _second},
                           {%IR.AtomType{value: :microsecond}, _microsecond},
                           {%IR.AtomType{value: :time_zone}, _time_zone},
                           {%IR.AtomType{value: :zone_abbr}, _zone_abbr},
                           {%IR.AtomType{value: :utc_offset}, _utc_offset},
                           {%IR.AtomType{value: :std_offset}, _std_offset}
                         ]
                       }
                     },
                     %IR.RemoteFunctionCall{
                       module: %IR.Variable{name: :calendar},
                       function: :datetime_to_string,
                       args: [
                         _year_arg,
                         _month_arg,
                         _day_arg,
                         _hour_arg,
                         _minute_arg,
                         _second_arg,
                         _microsecond_arg,
                         _time_zone_arg,
                         _zone_abbr_arg,
                         _utc_offset_arg,
                         _std_offset_arg
                       ]
                     }
                   ]
                 }
               }
             } = fun_def
    end

    # Dynamic dispatch assumption: String.Chars.NaiveDateTime.to_string/1 destructures
    # calendar from the struct in the body and calls
    # `calendar.naive_datetime_to_string(year, month, day, hour, minute, second, microsecond)`.
    #
    # Original source:
    #   def to_string(naive_datetime) do
    #     %{calendar: calendar, year: year, month: month, day: day, hour: hour,
    #       minute: minute, second: second, microsecond: microsecond} = naive_datetime
    #     calendar.naive_datetime_to_string(year, month, day, hour, minute, second, microsecond)
    #   end
    test "String.Chars.NaiveDateTime.to_string/1 dynamically dispatches calendar.naive_datetime_to_string/7",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, String.Chars.NaiveDateTime, :to_string, 1)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [%IR.Variable{name: :naive_datetime}],
                 body: %IR.Block{
                   expressions: [
                     %IR.MatchOperator{
                       left: %IR.MapType{
                         data: [
                           {%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}},
                           {%IR.AtomType{value: :year}, _year},
                           {%IR.AtomType{value: :month}, _month},
                           {%IR.AtomType{value: :day}, _day},
                           {%IR.AtomType{value: :hour}, _hour},
                           {%IR.AtomType{value: :minute}, _minute},
                           {%IR.AtomType{value: :second}, _second},
                           {%IR.AtomType{value: :microsecond}, _microsecond}
                         ]
                       }
                     },
                     %IR.RemoteFunctionCall{
                       module: %IR.Variable{name: :calendar},
                       function: :naive_datetime_to_string,
                       args: [
                         _year_arg,
                         _month_arg,
                         _day_arg,
                         _hour_arg,
                         _minute_arg,
                         _second_arg,
                         _microsecond_arg
                       ]
                     }
                   ]
                 }
               }
             } = fun_def
    end

    # Dynamic dispatch assumption: String.Chars.Time.to_string/1 destructures calendar
    # from the struct in the body and calls
    # `calendar.time_to_string(hour, minute, second, microsecond)`.
    #
    # Original source:
    #   def to_string(time) do
    #     %{hour: hour, minute: minute, second: second,
    #       microsecond: microsecond, calendar: calendar} = time
    #     calendar.time_to_string(hour, minute, second, microsecond)
    #   end
    test "String.Chars.Time.to_string/1 dynamically dispatches calendar.time_to_string/4",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, String.Chars.Time, :to_string, 1)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [%IR.Variable{name: :time}],
                 body: %IR.Block{
                   expressions: [
                     %IR.MatchOperator{
                       left: %IR.MapType{
                         data: [
                           {%IR.AtomType{value: :hour}, _hour},
                           {%IR.AtomType{value: :minute}, _minute},
                           {%IR.AtomType{value: :second}, _second},
                           {%IR.AtomType{value: :microsecond}, _microsecond},
                           {%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}}
                         ]
                       }
                     },
                     %IR.RemoteFunctionCall{
                       module: %IR.Variable{name: :calendar},
                       function: :time_to_string,
                       args: [_hour_arg, _minute_arg, _second_arg, _microsecond_arg]
                     }
                   ]
                 }
               }
             } = fun_def
    end

    # Dynamic dispatch assumption: Time.convert/2 receives calendar as a parameter and
    # calls `calendar.time_from_day_fraction(day_fraction)`.
    #
    # Original source:
    #   def convert(%{microsecond: {_, precision}} = time, calendar) do
    #     {hour, minute, second, {microsecond, _}} =
    #       time
    #       |> to_day_fraction()
    #       |> calendar.time_from_day_fraction()
    #     ...
    #   end
    test "Time.convert/2 dynamically dispatches calendar.time_from_day_fraction/1",
         %{ir_plt: ir_plt} do
      fun_defs = find_fun_defs(ir_plt, Time, :convert, 2)
      assert [_clause_1, clause_2] = fun_defs

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [_time, %IR.Variable{name: :calendar}],
                 body: %IR.Block{
                   expressions: [
                     %IR.MatchOperator{
                       right: %IR.RemoteFunctionCall{
                         module: %IR.Variable{name: :calendar},
                         function: :time_from_day_fraction,
                         args: [_day_fraction]
                       }
                     },
                     _struct_assignment,
                     _ok_tuple
                   ]
                 }
               }
             } = clause_2
    end

    # Dynamic dispatch assumption: Time.from_seconds_after_midnight/3 receives calendar
    # as a parameter (default Calendar.ISO) and calls
    # `calendar.time_from_day_fraction({seconds_in_day, @seconds_per_day})`.
    #
    # Original source:
    #   def from_seconds_after_midnight(seconds, microsecond \\ {0, 0}, calendar \\ Calendar.ISO)
    #       when is_integer(seconds) do
    #     seconds_in_day = Integer.mod(seconds, @seconds_per_day)
    #     {hour, minute, second, {_, _}} =
    #       calendar.time_from_day_fraction({seconds_in_day, @seconds_per_day})
    #     ...
    #   end
    test "Time.from_seconds_after_midnight/3 dynamically dispatches calendar.time_from_day_fraction/1",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, Time, :from_seconds_after_midnight, 3)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [_seconds, _microsecond, %IR.Variable{name: :calendar}],
                 body: %IR.Block{
                   expressions: [
                     _seconds_in_day,
                     %IR.MatchOperator{
                       right: %IR.RemoteFunctionCall{
                         module: %IR.Variable{name: :calendar},
                         function: :time_from_day_fraction,
                         args: [_day_fraction]
                       }
                     }
                     | _rest
                   ]
                 }
               }
             } = fun_def
    end

    # Dynamic dispatch assumption: Time.new/5 receives calendar as a parameter
    # (default Calendar.ISO) and calls `calendar.valid_time?(hour, minute, second, microsecond)`.
    #
    # Original source:
    #   def new(hour, minute, second, {microsecond, precision}, calendar)
    #       when is_integer(hour) and ... do
    #     case calendar.valid_time?(hour, minute, second, {microsecond, precision}) do
    #       ...
    #     end
    #   end
    test "Time.new/5 dynamically dispatches calendar.valid_time?/4",
         %{ir_plt: ir_plt} do
      fun_defs = find_fun_defs(ir_plt, Time, :new, 5)
      assert [_clause_1, clause_2] = fun_defs

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [_hour, _minute, _second, _microsecond, %IR.Variable{name: :calendar}],
                 body: %IR.Block{
                   expressions: [
                     %IR.Case{
                       condition: %IR.RemoteFunctionCall{
                         module: %IR.Variable{name: :calendar},
                         function: :valid_time?,
                         args: [_hour_arg, _minute_arg, _second_arg, _microsecond_arg]
                       }
                     }
                   ]
                 }
               }
             } = clause_2
    end

    # Dynamic dispatch assumption: Time.shift/2 extracts calendar from the struct
    # and calls `calendar.shift_time(hour, minute, second, microsecond, duration)`.
    # Time.shift/2 was added in Elixir 1.17.0.
    #
    # Original source:
    #   def shift(%{calendar: calendar} = time, duration) do
    #     %{hour: hour, minute: minute, second: second, microsecond: microsecond} = time
    #     {hour, minute, second, microsecond} =
    #       calendar.shift_time(hour, minute, second, microsecond, __duration__!(duration))
    #     ...
    #   end
    if Version.match?(System.version(), ">= 1.17.0") do
      test "Time.shift/2 dynamically dispatches calendar.shift_time/5",
           %{ir_plt: ir_plt} do
        assert [fun_def] = find_fun_defs(ir_plt, Time, :shift, 2)

        assert %IR.FunctionDefinition{
                 clause: %IR.FunctionClause{
                   params: [
                     %IR.MatchOperator{
                       left: %IR.MapType{
                         data: [{%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}}]
                       }
                     },
                     _duration
                   ],
                   body: %IR.Block{
                     expressions: [
                       _destructure,
                       %IR.MatchOperator{
                         right: %IR.RemoteFunctionCall{
                           module: %IR.Variable{name: :calendar},
                           function: :shift_time,
                           args: [_hour, _minute, _second, _microsecond, _duration_arg]
                         }
                       }
                       | _rest
                     ]
                   }
                 }
               } = fun_def
      end
    end

    # Dynamic dispatch assumption: Time.to_day_fraction/1 (private) extracts calendar
    # from the struct and calls `calendar.time_to_day_fraction(hour, minute, second, microsecond)`.
    #
    # Original source:
    #   defp to_day_fraction(%{hour: hour, minute: minute, second: second,
    #          microsecond: {_, _} = microsecond, calendar: calendar}) do
    #     calendar.time_to_day_fraction(hour, minute, second, microsecond)
    #   end
    test "Time.to_day_fraction/1 dynamically dispatches calendar.time_to_day_fraction/4",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, Time, :to_day_fraction, 1)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [
                   %IR.MapType{
                     data: [
                       {%IR.AtomType{value: :hour}, _hour},
                       {%IR.AtomType{value: :minute}, _minute},
                       {%IR.AtomType{value: :second}, _second},
                       {%IR.AtomType{value: :microsecond}, _microsecond},
                       {%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}}
                     ]
                   }
                 ],
                 body: %IR.Block{
                   expressions: [
                     %IR.RemoteFunctionCall{
                       module: %IR.Variable{name: :calendar},
                       function: :time_to_day_fraction,
                       args: [_hour_arg, _minute_arg, _second_arg, _microsecond_arg]
                     }
                   ]
                 }
               }
             } = fun_def
    end

    # Dynamic dispatch assumption: Time.to_string/1 extracts calendar from the struct
    # and calls `calendar.time_to_string(hour, minute, second, microsecond)`.
    #
    # Original source:
    #   def to_string(%{hour: hour, minute: minute, second: second,
    #         microsecond: microsecond, calendar: calendar}) do
    #     calendar.time_to_string(hour, minute, second, microsecond)
    #   end
    test "Time.to_string/1 dynamically dispatches calendar.time_to_string/4",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, Time, :to_string, 1)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 params: [
                   %IR.MapType{
                     data: [
                       {%IR.AtomType{value: :hour}, _hour},
                       {%IR.AtomType{value: :minute}, _minute},
                       {%IR.AtomType{value: :second}, _second},
                       {%IR.AtomType{value: :microsecond}, _microsecond},
                       {%IR.AtomType{value: :calendar}, %IR.Variable{name: :calendar}}
                     ]
                   }
                 ],
                 body: %IR.Block{
                   expressions: [
                     %IR.RemoteFunctionCall{
                       module: %IR.Variable{name: :calendar},
                       function: :time_to_string,
                       args: [_hour_arg, _minute_arg, _second_arg, _microsecond_arg]
                     }
                   ]
                 }
               }
             } = fun_def
    end

    # Original source:
    #   defimpl Protocol1, for: Integer do
    #     def my_fun(_data), do: :ok
    #   end
    #
    # Expanded (Elixir >= 1.16):
    #   def __impl__(:for), do: Integer
    #   def __impl__(:protocol), do: Protocol1
    #
    # Expanded (Elixir < 1.16):
    #   def __impl__(:for), do: Integer
    #   def __impl__(:protocol), do: Protocol1
    #   def __impl__(:target), do: Protocol1.Integer
    test "__impl__/1 clauses have 'for' and 'protocol' module atoms in body",
         %{ir_plt: ir_plt} do
      fun_defs = find_fun_defs(ir_plt, Protocol1.Integer, :__impl__, 1)

      {for_clause, protocol_clause} =
        if Version.match?(System.version(), ">= 1.16.0") do
          assert [for_clause, protocol_clause] = fun_defs
          {for_clause, protocol_clause}
        else
          assert [target_clause, for_clause, protocol_clause] = fun_defs

          assert target_clause == %IR.FunctionDefinition{
                   name: :__impl__,
                   arity: 1,
                   visibility: :public,
                   clause: %IR.FunctionClause{
                     params: [%IR.AtomType{value: :target}],
                     guards: [],
                     body: %IR.Block{
                       expressions: [%IR.AtomType{value: Protocol1.Integer}]
                     },
                     line: 2,
                     blame: %{params: [":target"], guards: []}
                   }
                 }

          {for_clause, protocol_clause}
        end

      assert for_clause == %IR.FunctionDefinition{
               name: :__impl__,
               arity: 1,
               visibility: :public,
               clause: %IR.FunctionClause{
                 params: [%IR.AtomType{value: :for}],
                 guards: [],
                 body: %IR.Block{
                   expressions: [%IR.AtomType{value: Integer}]
                 },
                 line: 2,
                 blame: %{params: [":for"], guards: []}
               }
             }

      assert protocol_clause == %IR.FunctionDefinition{
               name: :__impl__,
               arity: 1,
               visibility: :public,
               clause: %IR.FunctionClause{
                 params: [%IR.AtomType{value: :protocol}],
                 guards: [],
                 body: %IR.Block{
                   expressions: [%IR.AtomType{value: Protocol1}]
                 },
                 line: 2,
                 blame: %{params: [":protocol"], guards: []}
               }
             }
    end

    # Original source:
    #   defprotocol Protocol1 do
    #     def my_fun(data)
    #   end
    #
    # Expanded (after consolidation):
    #   def __protocol__(:module), do: Protocol1
    #   def __protocol__(:functions), do: [my_fun: 1]
    #   def __protocol__(:consolidated?), do: true
    #   def __protocol__(:impls), do: {:consolidated, [Struct1, Integer]}
    test "__protocol__/1 clauses have module atoms in body (protocol module and implementations)",
         %{ir_plt: ir_plt} do
      fun_defs = find_fun_defs(ir_plt, Protocol1, :__protocol__, 1)

      assert [module_clause, functions_clause, consolidated_clause, impls_clause] = fun_defs

      assert module_clause == %IR.FunctionDefinition{
               name: :__protocol__,
               arity: 1,
               visibility: :public,
               clause: %IR.FunctionClause{
                 params: [%IR.AtomType{value: :module}],
                 guards: [],
                 body: %IR.Block{
                   expressions: [%IR.AtomType{value: Protocol1}]
                 },
                 line: 2,
                 blame: %{params: [":module"], guards: []}
               }
             }

      assert functions_clause == %IR.FunctionDefinition{
               name: :__protocol__,
               arity: 1,
               visibility: :public,
               clause: %IR.FunctionClause{
                 params: [%IR.AtomType{value: :functions}],
                 guards: [],
                 body: %IR.Block{
                   expressions: [
                     %IR.ListType{
                       data: [
                         %IR.TupleType{
                           data: [
                             %IR.AtomType{value: :my_fun},
                             %IR.IntegerType{value: 1}
                           ]
                         }
                       ]
                     }
                   ]
                 },
                 line: 2,
                 blame: %{params: [":functions"], guards: []}
               }
             }

      assert consolidated_clause == %IR.FunctionDefinition{
               name: :__protocol__,
               arity: 1,
               visibility: :public,
               clause: %IR.FunctionClause{
                 params: [%IR.AtomType{value: :consolidated?}],
                 guards: [],
                 body: %IR.Block{
                   expressions: [%IR.AtomType{value: true}]
                 },
                 line: 2,
                 blame: %{params: [":consolidated?"], guards: []}
               }
             }

      assert impls_clause == %IR.FunctionDefinition{
               name: :__protocol__,
               arity: 1,
               visibility: :public,
               clause: %IR.FunctionClause{
                 params: [%IR.AtomType{value: :impls}],
                 guards: [],
                 body: %IR.Block{
                   expressions: [
                     %IR.TupleType{
                       data: [
                         %IR.AtomType{value: :consolidated},
                         %IR.ListType{
                           data: [
                             %IR.AtomType{value: Struct1},
                             %IR.AtomType{value: Integer}
                           ]
                         }
                       ]
                     }
                   ]
                 },
                 line: 2,
                 blame: %{params: [":impls"], guards: []}
               }
             }
    end

    # Original source:
    #   defprotocol Protocol1 do
    #     def my_fun(data)
    #   end
    #
    # Expanded (after consolidation):
    #   def impl_for(%{__struct__: x}) when is_atom(x), do: struct_impl_for(x)
    #   def impl_for(x) when is_integer(x), do: Protocol1.Integer
    #   def impl_for(_), do: nil
    test "impl_for/1 clauses have module atoms in body and struct dispatch calls struct_impl_for/1",
         %{ir_plt: ir_plt} do
      fun_defs = find_fun_defs(ir_plt, Protocol1, :impl_for, 1)

      assert [struct_clause, integer_clause, catch_all_clause] = fun_defs

      # credo:disable-for-next-line Credo.Check.Design.DuplicatedCode
      assert struct_clause == %IR.FunctionDefinition{
               name: :impl_for,
               arity: 1,
               visibility: :public,
               clause: %IR.FunctionClause{
                 params: [
                   %IR.MapType{
                     data: [
                       {%IR.AtomType{value: :__struct__}, %IR.Variable{name: :x, version: -1}}
                     ]
                   }
                 ],
                 guards: [
                   %IR.RemoteFunctionCall{
                     module: %IR.AtomType{value: :erlang},
                     function: :is_atom,
                     args: [%IR.Variable{name: :x, version: -1}],
                     line: 2
                   }
                 ],
                 body: %IR.Block{
                   expressions: [
                     %IR.LocalFunctionCall{
                       function: :struct_impl_for,
                       args: [%IR.Variable{name: :x, version: -1}],
                       line: 2
                     }
                   ]
                 },
                 line: 2
               }
             }

      assert integer_clause == %IR.FunctionDefinition{
               name: :impl_for,
               arity: 1,
               visibility: :public,
               clause: %IR.FunctionClause{
                 params: [%IR.Variable{name: :x, version: -1}],
                 guards: [
                   %IR.RemoteFunctionCall{
                     module: %IR.AtomType{value: :erlang},
                     function: :is_integer,
                     args: [%IR.Variable{name: :x, version: -1}],
                     line: 2
                   }
                 ],
                 body: %IR.Block{
                   expressions: [
                     %IR.AtomType{value: Protocol1.Integer}
                   ]
                 },
                 line: 2
               }
             }

      assert catch_all_clause == %IR.FunctionDefinition{
               name: :impl_for,
               arity: 1,
               visibility: :public,
               clause: %IR.FunctionClause{
                 params: [%IR.MatchPlaceholder{}],
                 guards: [],
                 body: %IR.Block{
                   expressions: [%IR.AtomType{value: nil}]
                 },
                 line: 2
               }
             }
    end

    # Original source:
    #   defprotocol Protocol1 do
    #     def my_fun(data)
    #   end
    #
    # Expanded (Elixir >= 1.18):
    #   def impl_for!(data) do
    #     case impl_for(data) do
    #       x when x == false or x == nil ->
    #         :erlang.error(Protocol.UndefinedError.exception(
    #           protocol: Protocol1, value: data, description: ""))
    #       x -> x
    #     end
    #   end
    #
    # Expanded (Elixir < 1.18):
    #   def impl_for!(data) do
    #     case impl_for(data) do
    #       x when x == false or x == nil ->
    #         :erlang.error(Protocol.UndefinedError.exception(
    #           protocol: Protocol1, value: data))
    #       x -> x
    #     end
    #   end
    test "impl_for!/1 body calls impl_for/1 and has protocol module atom in error path",
         %{ir_plt: ir_plt} do
      assert [clause] = find_fun_defs(ir_plt, Protocol1, :impl_for!, 1)

      exception_keyword_data =
        if Version.match?(System.version(), ">= 1.18.0") do
          [
            %IR.TupleType{
              data: [
                %IR.AtomType{value: :protocol},
                %IR.AtomType{value: Protocol1}
              ]
            },
            %IR.TupleType{
              data: [
                %IR.AtomType{value: :value},
                %IR.Variable{name: :data, version: 0}
              ]
            },
            %IR.TupleType{
              data: [
                %IR.AtomType{value: :description},
                %IR.StringType{value: ""}
              ]
            }
          ]
        else
          [
            %IR.TupleType{
              data: [
                %IR.AtomType{value: :protocol},
                %IR.AtomType{value: Protocol1}
              ]
            },
            %IR.TupleType{
              data: [
                %IR.AtomType{value: :value},
                %IR.Variable{name: :data, version: 0}
              ]
            }
          ]
        end

      assert clause == %IR.FunctionDefinition{
               name: :impl_for!,
               arity: 1,
               visibility: :public,
               clause: %IR.FunctionClause{
                 params: [%IR.Variable{name: :data, version: 0}],
                 guards: [],
                 body: %IR.Block{
                   expressions: [
                     %IR.Case{
                       line: 2,
                       condition: %IR.LocalFunctionCall{
                         function: :impl_for,
                         args: [%IR.Variable{name: :data, version: 0}],
                         line: 2
                       },
                       clauses: [
                         %IR.Clause{
                           match: %IR.Variable{name: :x, version: 1},
                           guards: [
                             %IR.RemoteFunctionCall{
                               module: %IR.AtomType{value: :erlang},
                               function: :orelse,
                               args: [
                                 %IR.RemoteFunctionCall{
                                   module: %IR.AtomType{value: :erlang},
                                   function: :"=:=",
                                   args: [
                                     %IR.Variable{name: :x, version: 1},
                                     %IR.AtomType{value: false}
                                   ],
                                   line: 2
                                 },
                                 %IR.RemoteFunctionCall{
                                   module: %IR.AtomType{value: :erlang},
                                   function: :"=:=",
                                   args: [
                                     %IR.Variable{name: :x, version: 1},
                                     %IR.AtomType{value: nil}
                                   ],
                                   line: 2
                                 }
                               ],
                               line: 2
                             }
                           ],
                           body: %IR.Block{
                             expressions: [
                               %IR.RemoteFunctionCall{
                                 module: %IR.AtomType{value: :erlang},
                                 function: :error,
                                 args: [
                                   %IR.RemoteFunctionCall{
                                     module: %IR.AtomType{value: Protocol.UndefinedError},
                                     function: :exception,
                                     args: [
                                       %IR.ListType{data: exception_keyword_data}
                                     ],
                                     line: 2
                                   }
                                 ],
                                 line: 2
                               }
                             ]
                           }
                         },
                         %IR.Clause{
                           match: %IR.Variable{name: :x, version: 2},
                           guards: [],
                           body: %IR.Block{
                             expressions: [%IR.Variable{name: :x, version: 2}]
                           }
                         }
                       ]
                     }
                   ]
                 },
                 line: 2
               }
             }
    end

    # Kernel.raise with a compile-time-known exception module expands to
    # :erlang.error/1, without any error_info option, so no formatter edge
    # is derived from such raise sites.
    #
    # Original source:
    #   raise ArgumentError, "my message"
    test "raise with a known exception module expands to :erlang.error/1 without error_info",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, Module41, :my_fun_1, 0)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 body: %IR.Block{
                   expressions: [
                     %IR.RemoteFunctionCall{
                       module: %IR.AtomType{value: :erlang},
                       function: :error,
                       args: [
                         %IR.RemoteFunctionCall{
                           module: %IR.AtomType{value: ArgumentError},
                           function: :exception,
                           args: [%IR.StringType{value: "my message"}]
                         }
                       ]
                     }
                   ]
                 }
               }
             } = fun_def
    end

    # Kernel.raise with a message expands to :erlang.error/3 whose error_info
    # option names Exception as the format module, so the EEP-54 resolution
    # derives an Exception.format_error/2 formatter edge from such raise sites.
    #
    # Original source:
    #   raise "my message"
    test "raise with a message expands to :erlang.error/3 with the Exception formatter error_info",
         %{ir_plt: ir_plt} do
      assert [fun_def] = find_fun_defs(ir_plt, Module41, :my_fun_2, 0)

      assert %IR.FunctionDefinition{
               clause: %IR.FunctionClause{
                 body: %IR.Block{
                   expressions: [
                     %IR.RemoteFunctionCall{
                       module: %IR.AtomType{value: :erlang},
                       function: :error,
                       args: [
                         %IR.RemoteFunctionCall{
                           module: %IR.AtomType{value: RuntimeError},
                           function: :exception,
                           args: [%IR.StringType{value: "my message"}]
                         },
                         %IR.AtomType{value: :none},
                         %IR.ListType{
                           data: [
                             %IR.TupleType{
                               data: [
                                 %IR.AtomType{value: :error_info},
                                 %IR.MapType{
                                   data: [
                                     {%IR.AtomType{value: :module},
                                      %IR.AtomType{value: Exception}}
                                   ]
                                 }
                               ]
                             }
                           ]
                         }
                       ]
                     }
                   ]
                 }
               }
             } = fun_def
    end

    # Original source:
    #   defprotocol Protocol1 do
    #     def my_fun(data)
    #   end
    #
    # Expanded (after consolidation, one clause per struct + catch-all):
    #   defp struct_impl_for(Struct1), do: Protocol1.Struct1
    #   defp struct_impl_for(_), do: nil
    test "struct_impl_for/1 clauses have struct and implementation module atoms",
         %{ir_plt: ir_plt} do
      fun_defs = find_fun_defs(ir_plt, Protocol1, :struct_impl_for, 1)

      assert [struct_1_clause, catch_all_clause] = fun_defs

      assert struct_1_clause == %IR.FunctionDefinition{
               name: :struct_impl_for,
               arity: 1,
               visibility: :private,
               clause: %IR.FunctionClause{
                 params: [%IR.AtomType{value: Struct1}],
                 guards: [],
                 body: %IR.Block{
                   expressions: [
                     %IR.AtomType{value: Module.safe_concat(Protocol1, Struct1)}
                   ]
                 },
                 line: 2,
                 blame: %{params: [inspect(Struct1)], guards: []}
               }
             }

      assert catch_all_clause == %IR.FunctionDefinition{
               name: :struct_impl_for,
               arity: 1,
               visibility: :private,
               clause: %IR.FunctionClause{
                 params: [%IR.MatchPlaceholder{}],
                 guards: [],
                 body: %IR.Block{
                   expressions: [%IR.AtomType{value: nil}]
                 },
                 line: 2,
                 # Consolidation gives the catch-all param a context that Macro
                 # walking rejects, so its clause head can't be rendered.
                 blame: nil
               }
             }
    end
  end
end
