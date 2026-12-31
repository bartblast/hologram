defmodule Hologram.Compiler.LibraryIR do
  @moduledoc false

  # Builds library IR: the IR of an Elixir module with the bodies of only the functions that can give the
  # call graph an edge that their compiled code may not show (see
  # Hologram.Compiler.CallGraph.build_beam_module/4), and when asked for, the clause heads of the other
  # functions, which error reports show. Those edges are the calls that Hologram.Compiler.DynamicCallSites
  # finds, and with pausable execution on, also the children, the start functions and the servers that
  # Hologram.Compiler.OtpChildren finds. The functions are picked whether pausable execution is on or not,
  # so library IR doesn't depend on that setting.
  #
  # The functions are picked in the debug info, before the slow steps that turn it into IR. The rule
  # looks for what each of those edges needs, and doesn't check that the edge is there: a function kept
  # for nothing only costs time, while one left out by mistake loses an edge. So a change in what the two
  # modules above find may need a change here.

  import Hologram.Compiler.MFARunners, only: [is_mfa_runner: 3]

  alias BeamFile.DebugInfo
  alias Hologram.Compiler.Context
  alias Hologram.Compiler.DynamicCallSites
  alias Hologram.Compiler.IR
  alias Hologram.Compiler.Normalizer
  alias Hologram.Compiler.OtpBehaviours
  alias Hologram.Compiler.OtpChildren
  alias Hologram.Compiler.Transformer
  alias Hologram.Reflection

  # The bodies of these functions of a protocol are read when its clause heads are rendered, to leave
  # out the ones of the implementations that aren't in the bundle.
  @protocol_dispatchers [impl_for: 1, struct_impl_for: 1]

  @reflection_function_names DynamicCallSites.reflection_functions()
                             |> Keyword.keys()
                             |> Enum.uniq()

  @callback_module_functions OtpBehaviours.callback_module_functions()

  @switch_tuple_tags OtpBehaviours.switch_tuples()
                     |> Map.keys()
                     |> Enum.map(&elem(&1, 0))

  # The atoms that make a tuple one that OTP reads a module or a start function from. A child spec that
  # is a 6-tuple has a restart type, and its start function can have any name.
  @otp_tuple_atoms Enum.uniq(@switch_tuple_tags ++ OtpBehaviours.restarts())

  @typep definition ::
           {{atom, arity}, atom, keyword, [{keyword, [Macro.t()], [Macro.t()], Macro.t()}]}

  @doc """
  Returns the library IR of the given module: its definition IR with the bodies of only the functions whose
  guards or bodies can give the call graph an edge, the ones that call or capture such a function locally,
  directly or through others, since erlc can inline it into them, and `impl_for/1` and `struct_impl_for/1`.
  Macros are left out.

  With `heads?` true, the other functions have `nil` as their body, and the same params, guards and blame as
  in the full IR. With `heads?` false they are left out, so when no function keeps its body, the module
  definition has no expressions.

  `debug_info` is what `BeamFile.debug_info/1` returns for the module.
  """
  @spec build(
          module,
          %{
            :definitions => [definition],
            :module => module,
            optional(atom) => any
          },
          boolean
        ) :: IR.ModuleDefinition.t()
  def build(module, debug_info, heads?) do
    debug_info
    |> Map.update!(:definitions, &keep_definitions(&1, heads?))
    |> DebugInfo.ast()
    |> Normalizer.normalize()
    |> Transformer.transform(%Context{module: module})
  end

  # Adds the functions that call the given ones, directly or through others.
  defp add_callers([], _callers, kept), do: kept

  defp add_callers([function | functions], callers, kept) do
    new_functions =
      callers
      |> Map.get(function, [])
      |> Enum.reject(&MapSet.member?(kept, &1))

    add_callers(
      new_functions ++ functions,
      callers,
      MapSet.union(kept, MapSet.new(new_functions))
    )
  end

  # The local calls and captures in the given code, by name and arity. The names of special forms are
  # among them, which does no harm, since no function has such a name.
  defp collect_callees({:&, _meta_1, [{:/, _meta_2, [{function, _meta_3, context}, arity]}]}, acc)
       when is_atom(function) and is_atom(context),
       do: MapSet.put(acc, {function, arity})

  # A call of super names the overridden function in its meta.
  defp collect_callees({:super, meta, args}, acc) when is_list(args) do
    {_kind, function} = Keyword.get(meta, :super, {:def, :super})
    collect_callees(args, MapSet.put(acc, {function, length(args)}))
  end

  defp collect_callees({function, _meta, args}, acc) when is_atom(function) and is_list(args),
    do: collect_callees(args, MapSet.put(acc, {function, length(args)}))

  defp collect_callees({left, _meta, right}, acc),
    do: collect_callees(right, collect_callees(left, acc))

  defp collect_callees({left, right}, acc),
    do: collect_callees(right, collect_callees(left, acc))

  defp collect_callees(list, acc) when is_list(list),
    do: Enum.reduce(list, acc, &collect_callees/2)

  defp collect_callees(_ast, acc), do: acc

  # The function with only its clause heads.
  defp drop_body({function, kind, meta, clauses}) do
    head_clauses =
      Enum.map(clauses, fn {clause_meta, params, guards, _body} ->
        {clause_meta, params, guards, nil}
      end)

    {function, kind, meta, head_clauses}
  end

  # Whether the given code holds something that can give the call graph an edge. A pattern is taken for
  # any other code, since the left side of an arrow in a cond is an expression.
  defp edge?({{:., _meta_1, [module, function]}, _meta_2, args})
       when is_atom(module) and is_atom(function) and is_list(args),
       do: tracked_call?(module, function, length(args)) or edge?(args)

  defp edge?({{:., _meta_1, [module, function]}, _meta_2, args})
       when is_atom(function) and is_list(args),
       do: args != [] or function in @reflection_function_names or edge?(module)

  defp edge?(
         {:&, _meta_1,
          [{:/, _meta_2, [{{:., _meta_3, [module, _function]}, _meta_4, _args}, _arity]}]}
       ),
       do: not is_atom(module)

  # The module of a struct.
  defp edge?({:%, _meta, [module, map]}) when is_atom(module), do: edge?(map)
  defp edge?({:__struct__, module}) when is_atom(module), do: false

  # The name of a form, a local call or a variable.
  defp edge?({name, _meta, args}) when is_atom(name), do: is_list(args) and edge?(args)

  defp edge?({left, _meta, right}), do: edge?(left) or edge?(right)
  defp edge?({left, right}), do: edge?(left) or edge?(right)
  defp edge?(list) when is_list(list), do: Enum.any?(list, &edge?/1)

  defp edge?(atom) when is_atom(atom),
    do: atom in @otp_tuple_atoms or Reflection.alias?(atom) or OtpChildren.start_name?(atom)

  defp edge?(_ast), do: false

  defp keep_definitions(definitions, heads?) do
    function_defs =
      Enum.filter(definitions, fn {_function, kind, _meta, _clauses} -> kind in [:def, :defp] end)

    edge_functions =
      for {function, _kind, _meta, clauses} <- function_defs,
          Enum.any?(clauses, fn {_clause_meta, _params, guards, body} ->
            edge?(guards) or edge?(body)
          end),
          do: function

    kept =
      edge_functions
      |> add_callers(local_callers(edge_functions, function_defs), MapSet.new(edge_functions))
      |> MapSet.union(MapSet.new(@protocol_dispatchers))

    Enum.flat_map(function_defs, fn {function, _kind, _meta, _clauses} = function_def ->
      cond do
        MapSet.member?(kept, function) -> [function_def]
        heads? -> [drop_body(function_def)]
        true -> []
      end
    end)
  end

  defp local_callees(clauses) do
    Enum.reduce(clauses, MapSet.new(), fn {_meta, _params, guards, body}, acc ->
      collect_callees(body, collect_callees(guards, acc))
    end)
  end

  # The functions that call or capture each function locally. Not needed when no function is followed.
  defp local_callers([], _function_defs), do: %{}

  defp local_callers(_edge_functions, function_defs) do
    for {caller, _kind, _meta, clauses} <- function_defs,
        callee <- local_callees(clauses),
        reduce: %{} do
      acc -> Map.update(acc, callee, [caller], &[caller | &1])
    end
  end

  defp tracked_call?(:erlang, function, _arity) when function in [:apply, :make_fun], do: true

  defp tracked_call?(module, function, arity) when is_mfa_runner(module, function, arity),
    do: true

  defp tracked_call?(module, function, arity),
    do: is_map_key(@callback_module_functions, {module, function, arity})
end
