# Guards the switch of Elixir modules to the bytecode graph (see CallGraph.start/1's
# :beam_elixir_modules option): a page reaching into a few stdlib modules is walked twice, with
# every module built from its IR, and with those modules built from their BEAM files, and the
# two reaches are compared.
defmodule Hologram.Compiler.CallGraph.BytecodeParityTest do
  use Hologram.Test.BasicCase, async: false

  alias Hologram.Commons.PLT
  alias Hologram.Compiler
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.Digraph
  alias Hologram.Reflection
  alias Hologram.Test.Fixtures.Compiler.CallGraph.Module47
  alias Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module1, as: Page

  @erlang_js_dir Path.join([Reflection.root_dir(), "assets", "js", "erlang"])

  # Module47 holds a dynamic call on a parameter ({:param, i}), in a private function erlc
  # inlines into its caller.
  @beam_modules [Date, Enum, Hologram.Component, Kernel, Map, Module47, String]

  @callees [
    {Date, :to_iso8601, 1},
    {Enum, :map, 2},
    {Hologram.Component, :put_state, 3},
    {Kernel, :inspect, 2},
    {Map, :get, 3},
    {Module47, :my_fun_2, 1},
    {String, :split, 2}
  ]

  # The functions the bytecode reach may hold and the IR reach doesn't, each a call the compiled
  # code makes and the IR doesn't. The test also accepts what they call that the IR reach lacks,
  # which differs between versions: on Elixir 1.19 the lambda of
  # :elixir_erl_pass.no_parens_remote/2 formats its message with :io_lib.format/2. Collected on
  # Elixir 1.20 / OTP 29; other compiler versions may emit fewer of these calls, so the test asserts
  # only that nothing outside them shows up.
  @bytecode_only_mfas [
    # map.field compiles to a call of :elixir_erl_pass.no_parens_remote/2 when the map isn't known
    # to be a map, as in Kernel.inspect/2 and Hologram.Component.put_state/3. Its lambda raises
    # through :elixir_aliases.inspect/1 and warns of the deprecated no-parens call through
    # IO.warn_once/3, a manually ported function whose compiled code is still in the graph.
    {:elixir_erl_pass, :no_parens_remote, 2},
    {:elixir_aliases, :inspect, 1},
    {:elixir_config, :is_bootstrap, 0},
    {:elixir_config, :to_arity, 1},
    {:elixir_config, :warn, 2},
    {:ets, :update_counter, 4},
    # String.split_empty/3 builds a grapheme's binary from a list with it, in the code of
    # String.grapheme_to_binary/1 erlc inlined.
    {:erlang, :list_to_bitstring, 1}
  ]

  setup_all do
    module_info_plt = Compiler.build_module_info_plt!(PLT.start(), nil)

    {bytecode_reach, bytecode_graph} = build_reach(@beam_modules, module_info_plt)
    {ir_reach, _ir_graph} = build_reach([], module_info_plt)

    [
      bytecode_only_reach:
        bytecode_graph
        |> Digraph.reachable(@bytecode_only_mfas, visited_vertices: ir_reach)
        |> MapSet.new(),
      bytecode_reach: bytecode_reach,
      ir_reach: ir_reach
    ]
  end

  # The vertices the walk reaches from the runtime and a page whose template calls the callees, with
  # the given Elixir modules built from their BEAM files, and the call graph's graph.
  defp build_reach(beam_elixir_modules, module_info_plt) do
    call_graph =
      CallGraph.start(
        beam_elixir_modules: MapSet.new(beam_elixir_modules),
        erlang_info_plt: PLT.start(),
        erlang_js_dir: @erlang_js_dir,
        module_info_plt: module_info_plt
      )

    ir_plt = Compiler.build_missing_ir!(PLT.start(), [Page])
    CallGraph.build_for_module(call_graph, ir_plt, Page)
    Enum.each(@callees, &CallGraph.add_edge(call_graph, {Page, :template, 0}, &1))

    diff = %{added_modules: [Page], edited_modules: [], removed_modules: []}
    Compiler.build_reach!(call_graph, ir_plt, diff)

    {Agent.get(call_graph.pid, & &1.reach.reached_vertices), CallGraph.get_graph(call_graph)}
  end

  # The functions in the reach that a module defines under its own name: no lambda (-f/a-fun-N-),
  # no -inlined-f/a- function and no manually ported Elixir function, whose compiled code ships
  # only in the bytecode reach.
  defp named_mfas(reach) do
    manually_ported_mfas = MapSet.new(CallGraph.manually_ported_elixir_mfas())

    reach
    |> Enum.filter(fn
      {_module, function, _arity} = mfa when is_atom(function) ->
        named_function?(function) and not MapSet.member?(manually_ported_mfas, mfa)

      _vertex ->
        false
    end)
    |> MapSet.new()
  end

  # Whether erlc kept the function's name: a lambda and an -inlined- function are named -f/a-...-.
  defp named_function?(function) do
    function
    |> Atom.to_string()
    |> String.starts_with?("-")
    |> Kernel.not()
  end

  defp dynamic_calls(reach) do
    reach
    |> Enum.filter(&match?({:dynamic_call, _mfa, _function, _arity, _origin}, &1))
    |> MapSet.new()
  end

  defp indirect_calls(reach) do
    reach
    |> Enum.filter(&match?({:indirect_call, _mfa, _target, _arg_kinds}, &1))
    |> MapSet.new()
  end

  defp modules(reach) do
    reach
    |> Enum.filter(&is_atom/1)
    |> MapSet.new()
  end

  test "the bytecode reach holds no function the IR reach lacks, other than the known calls", %{
    bytecode_only_reach: bytecode_only_reach,
    bytecode_reach: bytecode_reach,
    ir_reach: ir_reach
  } do
    unexpected_mfas =
      bytecode_reach
      |> named_mfas()
      |> MapSet.difference(named_mfas(ir_reach))
      |> MapSet.difference(bytecode_only_reach)
      |> Enum.sort()

    assert unexpected_mfas == []
  end

  test "the bytecode reach holds every module the IR reach holds", %{
    bytecode_reach: bytecode_reach,
    ir_reach: ir_reach
  } do
    missing_modules =
      ir_reach
      |> modules()
      |> MapSet.difference(modules(bytecode_reach))

    assert missing_modules == MapSet.new()
  end

  test "the bytecode reach holds the dynamic calls of the IR reach", %{
    bytecode_reach: bytecode_reach,
    ir_reach: ir_reach
  } do
    dynamic_call = {:dynamic_call, {Module47, :my_fun_3, 1}, :__schema__, 1, {:param, 0}}

    assert dynamic_call in dynamic_calls(ir_reach)
    assert dynamic_calls(bytecode_reach) == dynamic_calls(ir_reach)
  end

  test "the bytecode reach holds the indirect calls of the IR reach", %{
    bytecode_reach: bytecode_reach,
    ir_reach: ir_reach
  } do
    assert MapSet.size(indirect_calls(ir_reach)) > 0

    missing_indirect_calls =
      ir_reach
      |> indirect_calls()
      |> MapSet.difference(indirect_calls(bytecode_reach))

    assert missing_indirect_calls == MapSet.new()
  end
end
