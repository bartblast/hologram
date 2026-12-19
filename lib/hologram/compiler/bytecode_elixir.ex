defmodule Hologram.Compiler.BytecodeElixir do
  @moduledoc """
  Decides which Elixir modules are compiled from their BEAM files (see `Hologram.Compiler.Bytecode`)
  rather than from their IR, and lists what their functions call.

  The unit is the module: compiled code and code encoded from IR call the private functions of their
  module in different ways. Every Elixir module is compiled from its BEAM file, unless:

    1. it's a protocol, whose dispatchers are pruned on IR,
    2. it has no BEAM file,
    3. the build ships one of its functions that the bytecode compiler can't compile yet, like one
       that receives messages or that a NIF replaces.

  The manually ported functions of such a module (see
  `Hologram.Compiler.CallGraph.manually_ported_elixir_mfas/0`) are left out.

  What is worked out for a build is kept in a PLT that lives as long as the build, which the call
  graph carries as its `bytecode_elixir_plt`. Without one, no Elixir module is compiled from its BEAM
  file.
  """

  alias Hologram.Commons.PLT
  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.Context
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Reflection

  @type calls :: %{{atom, arity} => MapSet.t(Context.call()) | :unsupported}

  @doc """
  Returns why the given Elixir module is compiled from its IR, or nil when it's compiled from its BEAM
  file.
  """
  @spec ir_reason(module, PLT.t() | nil) :: :protocol | :no_beam | nil
  def ir_reason(module, module_info_plt) do
    cond do
      Reflection.protocol?(module, module_info_plt) -> :protocol
      CompiledErlang.beam_path(module) == nil -> :no_beam
      true -> nil
    end
  end

  @doc """
  Returns the edges the calls of the given module's compiled functions added to the call graph beyond
  the ones its IR gave it, as `put_added_edges/3` recorded them. A module the build didn't build into
  the graph has none.
  """
  @spec list_added_edges(module, PLT.t()) :: [CallGraph.edge()]
  def list_added_edges(module, bytecode_elixir_plt) do
    case PLT.get(bytecode_elixir_plt, {:added_edges, module}) do
      {:ok, edges} -> edges
      :error -> []
    end
  end

  @doc """
  Returns what each function of the given module calls in its BEAM file (see
  `Hologram.Compiler.Bytecode.list_calls/1`), without the manually ported functions. The functions the
  BEAM file alone has, like the ones lambdas and comprehensions are compiled to, are among them.

  The calls are kept in the given PLT, so a build works them out once per module. The module must have
  a BEAM file.
  """
  @spec list_calls(module, PLT.t()) :: calls
  def list_calls(module, bytecode_elixir_plt) do
    case PLT.get(bytecode_elixir_plt, {:calls, module}) do
      {:ok, calls} ->
        calls

      :error ->
        calls =
          module
          |> CompiledErlang.beam_path()
          |> File.read!()
          |> CompiledErlang.beam_file()
          |> Bytecode.list_calls()
          |> Map.drop(list_manually_ported_functions(module))

        PLT.put(bytecode_elixir_plt, {:calls, module}, calls)

        calls
    end
  end

  @doc """
  Returns the functions the bytecode compiler can't compile yet among the given shipped MFAs, by
  module, for those of the given modules that have any. Such a module has to be compiled from its IR.
  """
  @spec list_unsupported_functions(Enumerable.t(mfa), MapSet.t(module), PLT.t()) :: %{
          module => [{atom, arity}]
        }
  def list_unsupported_functions(mfas, bytecode_elixir_modules, bytecode_elixir_plt) do
    mfas
    |> Enum.uniq()
    |> Enum.filter(fn {module, _function, _arity} ->
      MapSet.member?(bytecode_elixir_modules, module)
    end)
    |> Enum.filter(fn {module, function, arity} ->
      list_calls(module, bytecode_elixir_plt)[{function, arity}] == :unsupported
    end)
    |> Enum.sort()
    |> Enum.group_by(
      fn {module, _function, _arity} -> module end,
      fn {_module, function, arity} -> {function, arity} end
    )
  end

  @doc """
  Returns the functions of the given module that are manually ported to JavaScript.
  """
  @spec list_manually_ported_functions(module) :: [{atom, arity}]
  def list_manually_ported_functions(module) do
    for {^module, function, arity} <- CallGraph.manually_ported_elixir_mfas(),
        do: {function, arity}
  end

  @doc """
  Returns what of the given shipped MFAs is compiled from BEAM files and what from IR, as text: the
  totals, the modules left on IR with the reason, the modules compiled from their BEAM files with
  their shipped functions, and the edges the BEAM files added to the call graph beyond the IR's.

  Takes the unsupported functions as `list_unsupported_functions/3` returns them, which name their
  modules' reason.
  """
  @spec report(
          Enumerable.t(mfa),
          MapSet.t(module),
          %{module => [{atom, arity}]},
          PLT.t(),
          PLT.t() | nil
        ) :: String.t()
  def report(
        mfas,
        bytecode_elixir_modules,
        unsupported_functions,
        bytecode_elixir_plt,
        module_info_plt
      ) do
    {bytecode_functions, ir_functions} =
      mfas
      |> Enum.uniq()
      |> Enum.filter(fn {module, _function, _arity} -> Reflection.alias?(module) end)
      |> Enum.group_by(
        fn {module, _function, _arity} -> module end,
        fn {_module, function, arity} -> {function, arity} end
      )
      |> Enum.sort()
      |> Enum.split_with(fn {module, _functions} ->
        MapSet.member?(bytecode_elixir_modules, module)
      end)

    # An MFA the BEAM file doesn't define renders nothing.
    compiled =
      for {module, functions} <- bytecode_functions do
        calls = list_calls(module, bytecode_elixir_plt)
        {module, functions |> Enum.filter(&Map.has_key?(calls, &1)) |> Enum.sort()}
      end

    edges =
      bytecode_elixir_modules
      |> Enum.sort()
      |> Enum.flat_map(&list_added_edges(&1, bytecode_elixir_plt))

    IO.iodata_to_binary([
      "From bytecode: #{length(compiled)} modules, #{count_functions(compiled)} functions\n",
      "From IR: #{length(ir_functions)} modules, #{count_functions(ir_functions)} functions\n",
      "Call graph edges added beyond IR: #{length(edges)}\n",
      "\n== From IR ==\n",
      Enum.map(ir_functions, fn {module, functions} ->
        reason =
          case unsupported_functions do
            %{^module => unsupported} -> "unsupported #{format_functions(unsupported)}"
            _supported -> ir_reason(module, module_info_plt) || :not_in_graph
          end

        "#{inspect(module)} (#{reason}): #{format_functions(functions)}\n"
      end),
      "\n== From bytecode ==\n",
      Enum.map(compiled, fn {module, functions} ->
        "#{inspect(module)}: #{format_functions(functions)}\n"
      end),
      "\n== Edges added beyond IR ==\n",
      Enum.map(edges, fn {from, to} -> "#{inspect(from)} -> #{inspect(to)}\n" end)
    ])
  end

  @doc """
  Records the edges the calls of the given module's compiled functions added to the call graph beyond
  the ones its IR gave it.
  """
  @spec put_added_edges(module, [CallGraph.edge()], PLT.t()) :: PLT.t()
  def put_added_edges(module, edges, bytecode_elixir_plt) do
    PLT.put(bytecode_elixir_plt, {:added_edges, module}, edges)
  end

  @doc """
  Refuses a build with functions that await, given its async MFAs (see
  `Hologram.Compiler.CallGraph.list_async_mfas/1`), or returns `:ok`.

  Waiting code encoded from IR calls the async version of an Elixir function, which a function
  compiled from a BEAM file doesn't have. The manually ported functions, like `Task.await/1`, are in
  the set as soon as the graph names them, with nothing that awaits, so they don't count.

  Raises `Hologram.CompileError`.
  """
  @spec validate_async_mfas!(MapSet.t(mfa)) :: :ok
  def validate_async_mfas!(async_mfas) do
    waiting_mfas = Enum.reject(async_mfas, &(&1 in CallGraph.manually_ported_elixir_mfas()))

    if waiting_mfas != [] do
      raise Hologram.CompileError,
        message:
          "Elixir modules compiled from bytecode can't await yet, but these functions do: " <>
            format_mfas(waiting_mfas)
    end

    :ok
  end

  defp count_functions(functions_by_module) do
    Enum.sum_by(functions_by_module, fn {_module, functions} -> length(functions) end)
  end

  defp format_functions(functions) do
    Enum.map_join(functions, ", ", fn {function, arity} -> "#{function}/#{arity}" end)
  end

  defp format_mfas(mfas) do
    mfas
    |> Enum.sort()
    |> Enum.map_join(", ", fn {module, function, arity} ->
      Exception.format_mfa(module, function, arity)
    end)
  end
end
