defmodule Mix.Tasks.Holo.Compiler.PageExFunSizes do
  @moduledoc """
  Calculates the JavaScript size of each Elixir function that is included in the specified page module bundle.
  The results are sorted by size.

  The size of a function is the length of the JavaScript compiled for that function alone, before
  minification. An anonymous function is listed on its own, under the name the Erlang compiler gave it,
  like `:"-my_fun/1-fun-0-"`. Functions with no compiled JavaScript, like the ones ported by hand, are
  left out.

  The sizes don't add up to the size of the bundle. The constants and the module name are counted for
  each function that uses them, though the functions of one module share them in the bundle, and a
  protocol's dispatcher is measured with all of the protocol's implementations. Clause heads and local
  functions the runtime bundle has too aren't counted.

  ## Examples

      $ mix holo.compiler.page_ex_fun_sizes MyPageModule

  Where `MyPageModule` is the name of the page module you want to analyze.
  """

  use Mix.Task

  alias Hologram.Commons.PLT
  alias Hologram.Compiler
  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Compiler.DynamicCallGate
  alias Hologram.Compiler.PausableFunctions
  alias Hologram.Reflection

  @requirements ["app.config"]

  @doc false
  # Prints the sizes of the given page's functions, listed on the graph and with the gate that
  # Hologram.Compiler.build_bundle_pages_graph!/1 returns.
  @spec print_sizes(module, CallGraph.t(), DynamicCallGate.t()) :: :ok
  def print_sizes(page_module, call_graph, gate) do
    graph = CallGraph.get_graph(call_graph)
    analyses = PLT.start()

    mfas =
      graph
      |> CallGraph.list_page_mfas(page_module, analyses, CallGraph.module_info_plt(call_graph),
        gate: gate,
        server_only_functions: call_graph.server_only_functions
      )
      |> filter_elixir_mfas()

    # The sets a build compiles the page's functions with.
    mfa_sets = %{
      pausable_mfas: PausableFunctions.list(call_graph.erlang_info_plt),
      server_only_mfas: CallGraph.server_only_mfas(call_graph)
    }

    mfas
    |> calculate_fun_sizes(call_graph.erlang_info_plt, mfa_sets)
    |> sort_by_size_and_mfa()
    # credo:disable-for-next-line Credo.Check.Warning.IoInspect
    |> IO.inspect(limit: :infinity)

    :ok
  end

  @doc false
  @impl Mix.Task
  def run([page_module_name]) do
    page_module = String.to_existing_atom("Elixir." <> page_module_name)
    {call_graph, gate} = Compiler.build_bundle_pages_graph!(PLT.start())

    print_sizes(page_module, call_graph, gate)
  end

  # Each module's BEAM file is read once. The module's other functions are given as ones another bundle
  # has, so the JS of a function doesn't hold the local functions it calls.
  defp calculate_fun_sizes(mfas, erlang_info_plt, mfa_sets) do
    mfas
    |> Enum.group_by(
      fn {module, _fun, _arity} -> module end,
      fn {_module, fun, arity} -> {fun, arity} end
    )
    |> Enum.flat_map(fn {module, functions} ->
      info = PLT.get!(erlang_info_plt, module)
      compiled_functions = Enum.filter(functions, &compiled?(info, &1))

      calculate_module_fun_sizes(module, compiled_functions, info, mfa_sets)
    end)
  end

  # A module with no compiled functions may have no BEAM file to read.
  defp calculate_module_fun_sizes(_module, [], _info, _mfa_sets), do: []

  defp calculate_module_fun_sizes(module, functions, info, mfa_sets) do
    beam_file =
      info.beam_path
      |> File.read!()
      |> CompiledErlang.beam_file()

    Enum.map(functions, fn {fun, arity} = function ->
      size = compiled_fun_size(beam_file, function, info.skipped, mfa_sets)

      {{module, fun, arity}, size}
    end)
  end

  # A manually ported function and one that only the server can run are listed as compiled and as
  # skipped (see CompiledErlang.info/3).
  defp compiled?(info, function) do
    CompiledErlang.compiled?(info, function) and not MapSet.member?(info.skipped, function)
  end

  defp compiled_fun_size(beam_file, function, skipped, mfa_sets) do
    external =
      for %{name: name, arity: arity} <- beam_file.functions,
          {name, arity} != function,
          into: MapSet.new(),
          do: {name, arity}

    beam_file
    |> Bytecode.compile(Bytecode.families(),
      external: external,
      functions: MapSet.new([function]),
      pausable_mfas: mfa_sets.pausable_mfas,
      server_only_mfas: mfa_sets.server_only_mfas,
      skip: skipped,
      stacktraces?: Hologram.client_stacktraces?()
    )
    |> String.length()
  end

  defp filter_elixir_mfas(mfas) do
    Enum.filter(mfas, fn {module, _fun, _arity} -> Reflection.elixir_module?(module) end)
  end

  defp sort_by_size_and_mfa(fun_sizes) do
    Enum.sort(fun_sizes, fn {mfa_1, size_1}, {mfa_2, size_2} ->
      cond do
        size_1 > size_2 -> true
        size_1 == size_2 && mfa_1 < mfa_2 -> true
        true -> false
      end
    end)
  end
end
