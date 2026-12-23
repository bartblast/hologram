defmodule Hologram.Compiler.Bytecode.InliningTest do
  # The Erlang compiler inlines some small functions into their callers, and drops the ones nothing
  # calls anymore. The standard library's JS is compiled from its BEAM files, so it would then run
  # the BEAM's version in place of a manually ported function, or miss a dynamic dispatch edge. When
  # a test here fails after an Elixir or OTP upgrade, port the caller by hand too, or move the edge
  # to the functions that now make the call.

  use Hologram.Test.BasicCase, async: true

  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.IR
  alias Hologram.Reflection
  alias Hologram.Test.Fixtures.Compiler.Bytecode.Module4

  # The {caller, callee} pairs of the module's local calls to the given functions that its source
  # has and its BEAM file doesn't. A function's calls of itself are left out, since a ported one's
  # own body never runs.
  defp inlined_calls(module, functions) do
    beam_calls = beam_calls(module)
    source_callers = source_callers(module)

    for function <- functions,
        caller <- Map.get(source_callers, function, []),
        caller != function,
        not calls?(beam_calls, caller, function),
        uniq: true,
        do: {caller, function}
  end

  defp beam_calls(module) do
    module
    |> beam_file()
    |> Bytecode.list_calls()
  end

  defp beam_file(module) do
    {^module, binary, _path} = :code.get_object_code(module)
    BeamFile.read(binary)
  end

  # Whether the caller calls the function in the BEAM file, by itself or in one of its anonymous
  # functions, which are functions of their own there, named like `-map/2-fun-0-`.
  defp calls?(beam_calls, {name, arity} = caller, function) do
    Enum.any?(beam_calls, fn {{beam_name, _beam_arity} = beam_function, calls} ->
      (beam_function == caller or String.starts_with?("#{beam_name}", "-#{name}/#{arity}-")) and
        calls != :unsupported and MapSet.member?(calls, {:local, function})
    end)
  end

  # The {module, caller, function} triples where the caller has a copy of a function with dynamic
  # dispatch edges, made by the Erlang compiler, and lacks some of that function's edges. The original
  # function can still be in the BEAM file, since an exported one is kept there.
  defp callers_without_edges(edges) do
    callees = Enum.group_by(edges, &elem(&1, 0), &elem(&1, 1))

    functions_by_module =
      callees
      |> Map.keys()
      |> Enum.group_by(&elem(&1, 0), fn {_module, name, arity} -> {name, arity} end)

    for {module, functions} <- functions_by_module,
        {{caller_name, caller_arity} = caller, {name, arity} = function} <-
          inlined_calls(module, functions),
        caller_callees = Map.get(callees, {module, caller_name, caller_arity}, []),
        callees[{module, name, arity}] -- caller_callees != [],
        do: {module, caller, function}
  end

  # The functions of the Erlang module that call each function with a local call in its source, by
  # name and arity.
  defp erlang_source_callers(module) do
    {^module, binary, _path} = :code.get_object_code(module)

    {:ok, {^module, [abstract_code: {:raw_abstract_v1, forms}]}} =
      :beam_lib.chunks(binary, [:abstract_code])

    calls =
      for {:function, _position, name, arity, clauses} <- forms,
          callee <- local_callees(clauses),
          uniq: true,
          do: {callee, {name, arity}}

    Enum.group_by(calls, &elem(&1, 0), &elem(&1, 1))
  end

  defp local_callees({:call, _position, {:atom, _name_position, name}, args}) do
    [{name, length(args)} | local_callees(args)]
  end

  defp local_callees(form) when is_tuple(form) do
    form
    |> Tuple.to_list()
    |> local_callees()
  end

  defp local_callees([head | tail]), do: local_callees(head) ++ local_callees(tail)

  defp local_callees(_form), do: []

  # The functions of the module that call each function with a local call in its source, by name and
  # arity.
  defp source_callers(module) do
    if Reflection.elixir_module?(module) do
      function_defs =
        for %IR.FunctionDefinition{} = function_def <- IR.for_module(module).body.expressions,
            do: function_def

      CallGraph.ir_local_callers(function_defs)
    else
      erlang_source_callers(module)
    end
  end

  test "finds a call of a function the Erlang compiler inlined" do
    # Regex.names/1 calls the private maybe_import_pattern/1, which is inlined.
    assert {{:names, 1}, {:maybe_import_pattern, 1}} in inlined_calls(Regex, [
             {:maybe_import_pattern, 1}
           ])
  end

  test "no standard library module has a manually ported function of its own inlined" do
    std_lib_modules = MapSet.new(Reflection.list_std_lib_elixir_modules())

    functions_by_module =
      for {module, name, arity} <- CallGraph.manually_ported_elixir_mfas(),
          module in std_lib_modules,
          reduce: %{} do
        acc -> Map.update(acc, module, [{name, arity}], &[{name, arity} | &1])
      end

    assert Map.has_key?(functions_by_module, String)

    inlined =
      for {module, functions} <- functions_by_module,
          {caller, function} <- inlined_calls(module, functions),
          do: {module, caller, function}

    assert inlined == []
  end

  test "every caller in the dynamic dispatch edges is in its module's BEAM file" do
    callers_by_module =
      CallGraph.dynamic_dispatch_edges()
      |> Enum.map(fn {caller, _callee} -> caller end)
      |> Enum.uniq()
      |> Enum.group_by(fn {module, _name, _arity} -> module end)

    missing =
      for {module, callers} <- callers_by_module,
          functions = MapSet.new(beam_file(module).functions, &{&1.name, &1.arity}),
          {_module, name, arity} = caller <- callers,
          not MapSet.member?(functions, {name, arity}),
          do: caller

    assert missing == []
  end

  describe "copies of a function with dynamic dispatch edges" do
    @inlined_edges [
      {{Module4, :inlined, 2}, {Calendar.ISO, :leap_year?, 1}},
      {{Module4, :inlined, 2}, {Calendar.ISO, :shift_date, 4}}
    ]

    test "finds a caller the Erlang compiler copied an exported function into" do
      exports = beam_file(Module4).exports

      assert {:inlined, 2} in exports

      assert callers_without_edges(@inlined_edges) == [
               {Module4, {:calls_inlined, 1}, {:inlined, 2}}
             ]
    end

    test "finds a caller that has only some of the edges" do
      edges = [
        {{Module4, :calls_inlined, 1}, {Calendar.ISO, :shift_date, 4}} | @inlined_edges
      ]

      assert callers_without_edges(edges) == [{Module4, {:calls_inlined, 1}, {:inlined, 2}}]
    end

    test "leaves out a caller that has the edges itself" do
      edges =
        @inlined_edges ++
          for {_caller, callee} <- @inlined_edges, do: {{Module4, :calls_inlined, 1}, callee}

      assert callers_without_edges(edges) == []
    end

    test "leaves out a caller that still calls the function" do
      edges = [{{Module4, :not_inlined, 1}, {Calendar.ISO, :leap_year?, 1}}]

      assert callers_without_edges(edges) == []
    end

    test "finds the callers in the source of an Erlang module" do
      assert {:compile_error, 1} in source_callers(:elixir_errors)[{:compile_error, 3}]
    end

    test "no standard library function has a copy without the edges" do
      assert callers_without_edges(CallGraph.dynamic_dispatch_edges()) == []
    end
  end
end
