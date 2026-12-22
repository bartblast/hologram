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

  # The {caller, callee} pairs of the module's local calls to the given functions that its source
  # has and its BEAM file doesn't. A function's calls of itself are left out, since a ported one's
  # own body never runs.
  defp inlined_calls(module, functions) do
    beam_calls = beam_calls(module)

    function_defs =
      for %IR.FunctionDefinition{} = function_def <- IR.for_module(module).body.expressions,
          do: function_def

    ir_callers = CallGraph.ir_local_callers(function_defs)

    for function <- functions,
        caller <- Map.get(ir_callers, function, []),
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
end
