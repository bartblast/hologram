defmodule Hologram.Test.OtpModules do
  @moduledoc false

  # Cuts Erlang modules down to the functions a page would get, so that a run on them (see
  # Hologram.Test.BytecodeRunner) shows whether the call graph finds the code it needs.

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Compiler.Digraph
  alias Hologram.Reflection

  @erlang_js_dir Path.join([Reflection.root_dir(), "assets", "js", "erlang"])

  @doc """
  Returns the Erlang modules the call graph reaches from the given functions, each with only its
  reached functions that a build compiles, for the `:other_modules` option of
  `Hologram.Test.BytecodeRunner.run_js/4`. A call of a function that was cut out raises: one the
  modules name gives a missing result, and one made on a module in a variable gives undef, which OTP
  code can catch. In another process than the run's, like a server, either one ends that process, so
  a test has to check what the server does.

  Hand-ported functions are cut out too, and the runtime's ports run in their place. Every port is
  there whether it's reached or not, so a run doesn't show a missing edge to one. It doesn't show a
  missing edge to a function the code looks for with `function_exported/3` either. Elixir modules
  are left out.

  Needs pausable execution on (see `Hologram.pausable_execution?/0`), since a function with a
  receive isn't compiled without it.
  """
  @spec reached_modules([mfa]) :: [BeamFile.t()]
  def reached_modules(mfas) do
    {reached_mfas, infos} = walk(mfas)

    reached_mfas
    |> Enum.group_by(&elem(&1, 0), fn {_module, name, arity} -> {name, arity} end)
    |> Enum.map(fn {module, functions} -> cut_module(infos[module], functions) end)
    |> Enum.reject(&is_nil/1)
  end

  @doc """
  Returns the functions of Erlang modules the call graph reaches from the given functions, hand-ported
  ones included. Needs pausable execution on, like `reached_modules/1`.
  """
  @spec reached_mfas([mfa]) :: [mfa]
  def reached_mfas(mfas) do
    {reached_mfas, _infos} = walk(mfas)
    reached_mfas
  end

  # Adds the modules the walk reaches to the graph until it reaches no new one. Returns the reached
  # functions of Erlang modules and the info of each of those modules.
  defp build_reached(call_graph, mfas, infos) do
    reached_mfas =
      call_graph
      |> CallGraph.get_graph()
      |> Digraph.reachable(mfas)
      |> Enum.filter(&erlang_mfa?/1)

    new_modules =
      reached_mfas
      |> Enum.map(&elem(&1, 0))
      |> Enum.uniq()
      |> Enum.reject(&Map.has_key?(infos, &1))

    new_infos = Map.new(new_modules, &{&1, CompiledErlang.info(&1, @erlang_js_dir)})

    if new_infos == %{} do
      {reached_mfas, infos}
    else
      for {module, info} <- new_infos,
          do: CallGraph.build_beam_module(call_graph, module, info, nil)

      build_reached(call_graph, mfas, Map.merge(infos, new_infos))
    end
  end

  # Returns nil when none of the functions is compiled.
  defp cut_module(info, functions) do
    kept =
      functions
      |> Enum.filter(&CompiledErlang.compiled?(info, &1))
      |> MapSet.new()

    if MapSet.size(kept) > 0 do
      beam_file =
        info.beam_path
        |> File.read!()
        |> CompiledErlang.beam_file()

      %{
        beam_file
        | exports: MapSet.intersection(beam_file.exports, kept),
          functions: Enum.filter(beam_file.functions, &({&1.name, &1.arity} in kept))
      }
    end
  end

  defp erlang_mfa?({module, _function, _arity}), do: not Reflection.alias?(module)

  defp erlang_mfa?(_vertex), do: false

  # The reached functions of Erlang modules, and the info of each of those modules.
  defp walk(mfas) do
    if not Hologram.pausable_execution?() do
      raise ArgumentError, "pausable execution is off"
    end

    call_graph = CallGraph.start(erlang_js_dir: @erlang_js_dir)
    CallGraph.add_non_discoverable_edges(call_graph)
    Enum.each(mfas, &CallGraph.add_vertex(call_graph, &1))

    result = build_reached(call_graph, mfas, %{})
    CallGraph.stop(call_graph)

    result
  end
end
