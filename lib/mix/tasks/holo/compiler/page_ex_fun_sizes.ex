defmodule Mix.Tasks.Holo.Compiler.PageExFunSizes do
  @moduledoc """
  Calculates the JavaScript size of each Elixir function that is included in the specified page module bundle.
  The results are sorted by size.

  The functions of the modules compiled from bytecode (the Elixir standard library's and the ones in the
  `:bytecode_elixir_modules` setting) are left out: the sizes are of the JavaScript made from IR, which
  isn't what the bundle holds for them.

  ## Examples

      $ mix holo.compiler.page_ex_fun_sizes MyPageModule 

  Where `MyPageModule` is the name of the page module you want to analyze.
  """

  use Mix.Task

  alias Hologram.Commons.PLT
  alias Hologram.Compiler
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.Context
  alias Hologram.Compiler.Encoder
  alias Hologram.Compiler.IR
  alias Hologram.Reflection

  # See Hologram.Compiler.IR: a `%Context{}` default MapSet reads as concrete and won't unify
  # with the opaque `MapSet.t()` in the spec.
  @dialyzer {:no_opaque, {:calculate_encoded_fun_sizes, 2}}

  @requirements ["app.config"]

  @doc false
  @impl Mix.Task
  def run([page_module_name]) do
    page_module = String.to_existing_atom("Elixir." <> page_module_name)
    ir_plt = Compiler.build_ir_plt()

    {call_graph, gate} = build_call_graph(ir_plt, page_module)
    graph = CallGraph.get_graph(call_graph)
    analyses = PLT.start()

    mfas =
      graph
      |> CallGraph.list_page_mfas(page_module, analyses, CallGraph.module_info_plt(call_graph),
        gate: gate
      )
      |> filter_elixir_mfas()
      |> reject_bytecode_mfas()

    # Aggregated last, and only for the page's modules: a process holding every module's IR can
    # be slow for the VM to check while erased persistent terms are being freed, which may stall
    # the builds that run meanwhile.
    aggregated_funs =
      aggregate_funs(ir_plt, Enum.map(mfas, fn {module, _fun, _arity} -> module end))

    mfas
    |> calculate_encoded_fun_sizes(aggregated_funs)
    |> sort_by_size_and_mfa()
    # credo:disable-for-next-line Credo.Check.Warning.IoInspect
    |> IO.inspect(limit: :infinity)

    :ok
  end

  defp aggregate_funs(ir_plt, modules) do
    modules
    |> Enum.uniq()
    |> Enum.reduce(%{}, fn module, acc ->
      case PLT.get(ir_plt, module) do
        {:ok, module_def_ir} -> put_module_funs(acc, module, module_def_ir)
        :error -> acc
      end
    end)
  end

  # The pages graph, with the gate the compile task lists pages with (see
  # Hologram.Compiler.DynamicCallGate): what the runtime's dynamic calls open and the types every
  # page can hold are taken before the runtime's MFAs are removed, as the compile task does. The
  # types only synced rows bring are left out, since no data layer is derived here.
  defp build_call_graph(ir_plt, page_module) do
    ir_plt
    |> Compiler.build_bundle_call_graph!([page_module])
    |> CallGraph.remove_manually_ported_mfas()
    |> remove_runtime_mfas(ir_plt)
  end

  defp calculate_encoded_fun_sizes(mfas, aggregated_funs) do
    context = %Context{}

    Enum.reduce(mfas, [], fn {module, fun, arity} = mfa, acc ->
      case aggregated_funs[mfa] do
        {visibility, clauses} ->
          module_name = Reflection.module_name(module)

          output =
            Encoder.encode_elixir_function(module_name, fun, arity, visibility, clauses, context)

          [{mfa, String.length(output)} | acc]

        _fallback ->
          acc
      end
    end)
  end

  defp filter_elixir_mfas(mfas) do
    Enum.filter(mfas, fn {module, _fun, _arity} -> Reflection.elixir_module?(module) end)
  end

  defp put_module_funs(aggregated_funs, module, module_def_ir) do
    module_def_ir
    |> IR.aggregate_module_funs()
    |> Enum.reduce(aggregated_funs, fn {{function, arity}, fun_data}, acc ->
      Map.put(acc, {module, function, arity}, fun_data)
    end)
  end

  # TODO: in #2300, remove with Hologram.bytecode_elixir_modules/0.
  defp reject_bytecode_mfas(mfas) do
    bytecode_modules = MapSet.new(Hologram.bytecode_elixir_modules())

    Enum.reject(mfas, fn {module, _fun, _arity} -> MapSet.member?(bytecode_modules, module) end)
  end

  defp remove_runtime_mfas(call_graph, ir_plt) do
    runtime_mfas = CallGraph.list_runtime_mfas(call_graph)
    runtime_dynamic_calls = CallGraph.runtime_dynamic_calls(call_graph, runtime_mfas, ir_plt)

    held_types =
      Compiler.list_types_with_impl(
        CallGraph.page_impl_seeds(call_graph).types,
        CallGraph.module_info_plt(call_graph)
      )

    gate = %{
      beam_elixir_modules: call_graph.beam_elixir_modules,
      held_types: held_types,
      ir_plt: ir_plt,
      runtime: runtime_dynamic_calls
    }

    {CallGraph.remove_runtime_mfas!(call_graph, runtime_mfas), gate}
  end

  defp sort_by_size_and_mfa(encoded_fun_sizes) do
    Enum.sort(encoded_fun_sizes, fn {mfa_1, size_1}, {mfa_2, size_2} ->
      cond do
        size_1 > size_2 -> true
        size_1 == size_2 && mfa_1 < mfa_2 -> true
        true -> false
      end
    end)
  end
end
