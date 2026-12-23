defmodule Hologram.Compiler.DynamicCallSites do
  @moduledoc false

  # Finds the dynamic calls the compiler tracks: calls of a reflection function on a module the code
  # does not name, such as `mod.__changeset__()`. The reflection functions are Ecto's schema
  # reflection, __changeset__/0 and __schema__/1,2 (see reflection_functions/0); this has nothing to
  # do with Hologram.Reflection. A call on a named module needs no tracking: it gives the call graph
  # an edge to the function it calls. Neither does a call of a struct's __struct__/0,1: those load
  # with the struct type's chunks, wherever the module comes from (see
  # Hologram.Compiler.CallGraph.list_chunk_entries/2). Not every dynamic call is tracked: a call
  # whose function name is known only at runtime (`apply(mod, fun, args)` with a variable `fun`,
  # `:erlang.make_fun/3`) is not, since the call graph adds no edge for such calls and no function
  # reached only that way is bundled, reflection functions included.
  #
  # It also finds the indirect calls: calls that name their function but give the call graph no edge
  # to it, such as `mod.build(x)`, and those of :erlang.hibernate/3, which give it one only in a
  # module built from its BEAM file (see list_indirect_calls/1). Such a call can pass a value to a
  # function whose callers the graph knows only in part.
  #
  # And it finds the functions named by the spawn and hibernate/3 calls with everything written out,
  # which the call graph of a module built from its BEAM file has edges to (see
  # list_named_targets/1).

  import Hologram.Compiler.SpawnFunctions, only: [is_spawn: 3]

  alias Hologram.Compiler.Bytecode.NamedTargets
  alias Hologram.Compiler.IR
  alias Hologram.Compiler.SpawnFunctions

  @reflection_functions [
    {:__changeset__, 0},
    {:__schema__, 1},
    {:__schema__, 2}
  ]

  @names [:__changeset__, :__schema__]

  # What an argument of a call is: an atom written in the code, the calling clause's parameter at
  # the given index, or anything else.
  @type arg_kind :: :literal | {:param, non_neg_integer} | :other

  # The function an indirect call names: a nil module is one the code does not name, and a nil arity
  # one the code does not show, because the argument list is not written out.
  @type indirect_target :: {module | nil, atom, arity | nil}

  # An indirect call: the function it names and the kind of each argument, or nil when the arguments
  # are not known.
  @type indirect_call :: {indirect_target, [arg_kind] | nil}

  # The module a site calls the function on: the function's parameter at the given index, or
  # anything else.
  @type kind :: :open | {:param, non_neg_integer}

  @type site :: {atom, arity, kind}

  @doc """
  Lists the calls of the given function in the given clause of a function of the given module, one
  list per call, holding each argument's kind and IR. A call is a remote call with the callee's
  module written in the code, a local call when the callee is a function of the clause's module, or
  an apply/3, an `:erlang.hibernate/3` or a spawn (see `Hologram.Compiler.SpawnFunctions`) with the
  module, the function and the argument list written out. An argument is `:literal` when it is an
  atom written in the code, `{:param, index}` when it is the clause's parameter at that index, and
  `:other` otherwise. A call in an anonymous function keeps its arguments' kinds, since a closure
  sees the value its enclosing function was given.
  """
  @spec call_args(IR.FunctionClause.t(), module, mfa) :: [[{arg_kind, IR.t()}]]
  def call_args(%IR.FunctionClause{params: params, guards: guards, body: body}, module, callee) do
    [guards, body]
    |> collect_calls(module, callee, [])
    |> Enum.reverse()
    |> Enum.map(fn args -> Enum.map(args, &{arg_kind(&1, params), &1}) end)
  end

  @doc """
  Returns the reflection functions, as `{name, arity}` tuples.
  """
  @spec reflection_functions :: [{atom, arity}]
  def reflection_functions, do: @reflection_functions

  @doc """
  Lists the calls of reflection functions on a module the code does not name in the given function
  clause, each once, sorted. The kind of a call is `{:param, index}` when the module is the clause's
  parameter at that index, and `:open` otherwise. A call in an anonymous function keeps the kind,
  since a closure sees the value its enclosing function was given. The dot without parentheses
  counts as a call when the name is one of a zero-arity reflection function: the client runs
  `data.__changeset__` as a call when `data` is a module.
  """
  @spec list(IR.FunctionClause.t()) :: [site]
  def list(%IR.FunctionClause{params: params, guards: guards, body: body}) do
    [guards, body]
    |> collect_sites(params, [])
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  Lists the indirect calls in the given function clause, each once, sorted: the calls that name
  their function but may give the call graph no edge to it. They are a remote call on a module the
  code does not name, an apply/3 or a spawn (see `Hologram.Compiler.SpawnFunctions`) that names the
  function but not the module or that has no argument list written out, and an `:erlang.hibernate/3`
  or an `:erlang.make_fun/3` that names the function. A hibernate/3 counts with the module and the
  argument list written out too, since only the graph of a module built from its BEAM file has an
  edge for it. The kinds of the arguments are those of call_args/3, and nil when the argument list
  is not written out or the call only makes a function. A call with no arguments and a call whose
  arguments are all `:literal` are not listed, since neither can pass a function a module the code
  does not name.
  """
  @spec list_indirect_calls(IR.FunctionClause.t()) :: [indirect_call]
  def list_indirect_calls(%IR.FunctionClause{params: params, guards: guards, body: body}) do
    [guards, body]
    |> collect_indirect_calls(params, [])
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  Lists the functions named by the calls in the given function clause that run the function their
  args name (see `Hologram.Compiler.Bytecode.NamedTargets.naming_mfas/0`), for the calls with the
  module, the function and the argument list written out, each once, sorted. A call in an anonymous
  function counts too.
  """
  @spec list_named_targets(IR.FunctionClause.t()) :: [mfa]
  def list_named_targets(%IR.FunctionClause{body: body}) do
    body
    |> collect_named_targets([])
    |> Enum.uniq()
    |> Enum.sort()
  end

  # The call graph has an edge to the function an apply or a spawn with everything written out names.
  # In a module built from its BEAM file, a spawn's comes from list_named_targets/1.
  defp add_indirect_apply(calls, %IR.AtomType{}, _function, %IR.ListType{}, _params), do: calls

  defp add_indirect_apply(calls, module, function, args, params) do
    add_indirect_call(calls, module, function, args, params)
  end

  defp add_indirect_call(calls, module, function, %IR.ListType{data: args}, params) do
    arg_kinds = Enum.map(args, &arg_kind(&1, params))

    if Enum.all?(arg_kinds, &(&1 == :literal)) do
      calls
    else
      [{{named_module(module), function, length(args)}, arg_kinds} | calls]
    end
  end

  defp add_indirect_call(calls, module, function, _args, _params) do
    [{{named_module(module), function, nil}, nil} | calls]
  end

  defp add_site(sites, function, arity, module, params) do
    if {function, arity} in @reflection_functions do
      [{function, arity, kind(module, params)} | sites]
    else
      sites
    end
  end

  # An apply or a spawn on a module the code does not name calls the function on it.
  defp add_apply_sites(sites, %IR.AtomType{}, _function, _args, _params), do: sites

  defp add_apply_sites(sites, module, function, args, params) do
    function
    |> apply_arities(args)
    |> Enum.reduce(sites, &add_site(&2, function, &1, module, params))
  end

  # An apply or a spawn with an argument list written out calls the function with that many
  # arguments; with any other argument list, it can call the function with any arity it has.
  defp apply_arities(function, %IR.ListType{data: args}) do
    if {function, length(args)} in @reflection_functions, do: [length(args)], else: []
  end

  defp apply_arities(function, _args) do
    for {^function, arity} <- @reflection_functions, do: arity
  end

  defp arg_kind(%IR.AtomType{}, _params), do: :literal

  defp arg_kind(arg, params) do
    case param_index(arg, params) do
      nil -> :other
      index -> {:param, index}
    end
  end

  defp atom_ir?(ir), do: match?(%IR.AtomType{}, ir)

  # The argument lists of the calls of the callee, the last found first.
  defp collect_calls(
         %IR.RemoteFunctionCall{
           module: %IR.AtomType{value: :erlang},
           function: caller,
           args: [
             %IR.AtomType{value: module},
             %IR.AtomType{value: function},
             %IR.ListType{data: args}
           ]
         } = ir,
         clause_module,
         {module, function, arity} = callee,
         calls
       )
       when caller in [:apply, :hibernate] and length(args) == arity do
    collect_calls(Map.from_struct(ir), clause_module, callee, [args | calls])
  end

  defp collect_calls(
         %IR.RemoteFunctionCall{
           module: %IR.AtomType{value: caller_module},
           function: caller,
           args: caller_args
         } = ir,
         clause_module,
         callee,
         calls
       )
       when is_spawn(caller_module, caller, length(caller_args)) do
    direct_calls =
      if {caller_module, caller, length(caller_args)} == callee,
        do: [caller_args | calls],
        else: calls

    new_calls =
      case SpawnFunctions.split(caller_module, caller, caller_args, &atom_ir?/1) do
        {%IR.AtomType{value: module}, %IR.AtomType{value: function}, %IR.ListType{data: args},
         _other_args}
        when {module, function, length(args)} == callee ->
          [args | direct_calls]

        _no_call ->
          direct_calls
      end

    collect_calls(Map.from_struct(ir), clause_module, callee, new_calls)
  end

  defp collect_calls(
         %IR.RemoteFunctionCall{
           module: %IR.AtomType{value: module},
           function: function,
           args: args
         } = ir,
         clause_module,
         {module, function, arity} = callee,
         calls
       )
       when length(args) == arity do
    collect_calls(Map.from_struct(ir), clause_module, callee, [args | calls])
  end

  defp collect_calls(
         %IR.LocalFunctionCall{function: function, args: args} = ir,
         module,
         {module, function, arity} = callee,
         calls
       )
       when length(args) == arity do
    collect_calls(Map.from_struct(ir), module, callee, [args | calls])
  end

  defp collect_calls(%_struct{} = ir, clause_module, callee, calls) do
    ir
    |> Map.from_struct()
    |> Map.values()
    |> collect_calls(clause_module, callee, calls)
  end

  defp collect_calls(list, clause_module, callee, calls) when is_list(list) do
    Enum.reduce(list, calls, &collect_calls(&1, clause_module, callee, &2))
  end

  defp collect_calls(map, clause_module, callee, calls) when is_map(map) do
    map
    |> Map.to_list()
    |> collect_calls(clause_module, callee, calls)
  end

  defp collect_calls(tuple, clause_module, callee, calls) when is_tuple(tuple) do
    tuple
    |> Tuple.to_list()
    |> collect_calls(clause_module, callee, calls)
  end

  defp collect_calls(_ir, _clause_module, _callee, calls), do: calls

  defp collect_indirect_calls(
         %IR.RemoteFunctionCall{
           module: %IR.AtomType{value: :erlang},
           function: :apply,
           args: [module, %IR.AtomType{value: function}, args]
         },
         params,
         calls
       ) do
    new_calls = add_indirect_apply(calls, module, function, args, params)

    collect_indirect_calls([module, args], params, new_calls)
  end

  defp collect_indirect_calls(
         %IR.RemoteFunctionCall{
           module: %IR.AtomType{value: :erlang},
           function: :hibernate,
           args: [module, %IR.AtomType{value: function}, args]
         },
         params,
         calls
       ) do
    new_calls = add_indirect_call(calls, module, function, args, params)

    collect_indirect_calls([module, args], params, new_calls)
  end

  defp collect_indirect_calls(
         %IR.RemoteFunctionCall{
           module: %IR.AtomType{value: :erlang},
           function: :make_fun,
           args: [module, %IR.AtomType{value: function}, arity]
         },
         params,
         calls
       ) do
    new_calls =
      case arity do
        %IR.IntegerType{value: 0} ->
          calls

        %IR.IntegerType{value: value} ->
          [{{named_module(module), function, value}, nil} | calls]

        _arity ->
          [{{named_module(module), function, nil}, nil} | calls]
      end

    collect_indirect_calls([module, arity], params, new_calls)
  end

  defp collect_indirect_calls(
         %IR.RemoteFunctionCall{
           module: %IR.AtomType{value: caller_module},
           function: caller,
           args: caller_args
         },
         params,
         calls
       )
       when is_spawn(caller_module, caller, length(caller_args)) do
    new_calls =
      case SpawnFunctions.split(caller_module, caller, caller_args, &atom_ir?/1) do
        {module, %IR.AtomType{value: function}, args, _other_args} ->
          add_indirect_apply(calls, module, function, args, params)

        _no_call ->
          calls
      end

    collect_indirect_calls(caller_args, params, new_calls)
  end

  defp collect_indirect_calls(
         %IR.RemoteFunctionCall{module: module, function: function, args: args},
         params,
         calls
       ) do
    new_calls =
      if match?(%IR.AtomType{}, module),
        do: calls,
        else: add_indirect_call(calls, module, function, %IR.ListType{data: args}, params)

    collect_indirect_calls([module, args], params, new_calls)
  end

  defp collect_indirect_calls(%_struct{} = ir, params, calls) do
    ir
    |> Map.from_struct()
    |> Map.values()
    |> collect_indirect_calls(params, calls)
  end

  defp collect_indirect_calls(list, params, calls) when is_list(list) do
    Enum.reduce(list, calls, &collect_indirect_calls(&1, params, &2))
  end

  defp collect_indirect_calls(map, params, calls) when is_map(map) do
    map
    |> Map.to_list()
    |> collect_indirect_calls(params, calls)
  end

  defp collect_indirect_calls(tuple, params, calls) when is_tuple(tuple) do
    tuple
    |> Tuple.to_list()
    |> collect_indirect_calls(params, calls)
  end

  defp collect_indirect_calls(_ir, _params, calls), do: calls

  defp collect_named_targets(
         %IR.RemoteFunctionCall{
           module: %IR.AtomType{value: caller_module},
           function: caller,
           args: caller_args
         },
         targets
       ) do
    new_targets =
      if {caller_module, caller, length(caller_args)} in NamedTargets.naming_mfas(),
        do: named_target(caller_module, caller, caller_args) ++ targets,
        else: targets

    collect_named_targets(caller_args, new_targets)
  end

  defp collect_named_targets(%_struct{} = ir, targets) do
    ir
    |> Map.from_struct()
    |> Map.values()
    |> collect_named_targets(targets)
  end

  defp collect_named_targets(list, targets) when is_list(list) do
    Enum.reduce(list, targets, &collect_named_targets/2)
  end

  defp collect_named_targets(map, targets) when is_map(map) do
    map
    |> Map.to_list()
    |> collect_named_targets(targets)
  end

  defp collect_named_targets(tuple, targets) when is_tuple(tuple) do
    tuple
    |> Tuple.to_list()
    |> collect_named_targets(targets)
  end

  defp collect_named_targets(_ir, targets), do: targets

  defp collect_sites(
         %IR.DotOperator{left: left, right: %IR.AtomType{value: function}},
         params,
         sites
       )
       when function in @names do
    new_sites =
      if match?(%IR.AtomType{}, left), do: sites, else: add_site(sites, function, 0, left, params)

    collect_sites(left, params, new_sites)
  end

  defp collect_sites(
         %IR.RemoteFunctionCall{
           module: %IR.AtomType{value: :erlang},
           function: :apply,
           args: [module, %IR.AtomType{value: function}, args]
         },
         params,
         sites
       )
       when function in @names do
    collect_sites([module, args], params, add_apply_sites(sites, module, function, args, params))
  end

  defp collect_sites(
         %IR.RemoteFunctionCall{
           module: %IR.AtomType{value: caller_module},
           function: caller,
           args: caller_args
         },
         params,
         sites
       )
       when is_spawn(caller_module, caller, length(caller_args)) do
    new_sites =
      case SpawnFunctions.split(caller_module, caller, caller_args, &atom_ir?/1) do
        {module, %IR.AtomType{value: function}, args, _other_args} when function in @names ->
          add_apply_sites(sites, module, function, args, params)

        _no_site ->
          sites
      end

    collect_sites(caller_args, params, new_sites)
  end

  defp collect_sites(
         %IR.RemoteFunctionCall{module: module, function: function, args: args},
         params,
         sites
       )
       when function in @names do
    new_sites =
      if match?(%IR.AtomType{}, module),
        do: sites,
        else: add_site(sites, function, length(args), module, params)

    collect_sites([module, args], params, new_sites)
  end

  defp collect_sites(%_struct{} = ir, params, sites) do
    ir
    |> Map.from_struct()
    |> Map.values()
    |> collect_sites(params, sites)
  end

  defp collect_sites(list, params, sites) when is_list(list) do
    Enum.reduce(list, sites, &collect_sites(&1, params, &2))
  end

  defp collect_sites(map, params, sites) when is_map(map) do
    map
    |> Map.to_list()
    |> collect_sites(params, sites)
  end

  defp collect_sites(tuple, params, sites) when is_tuple(tuple) do
    tuple
    |> Tuple.to_list()
    |> collect_sites(params, sites)
  end

  defp collect_sites(_ir, _params, sites), do: sites

  defp kind(module, params) do
    case param_index(module, params) do
      nil -> :open
      index -> {:param, index}
    end
  end

  # The module the given expression names, or nil.
  defp named_module(%IR.AtomType{value: module}), do: module
  defp named_module(_expr), do: nil

  # The function the given call of a naming function names, in a list, or an empty list when the
  # module, the function or the args list is not written out. The naming functions that are not spawn
  # functions take exactly those three.
  defp named_target(caller_module, caller, caller_args) do
    named_args =
      case SpawnFunctions.split(caller_module, caller, caller_args, &atom_ir?/1) do
        {module, function, args, _other_args} -> [module, function, args]
        nil -> caller_args
      end

    case named_args do
      [%IR.AtomType{value: module}, %IR.AtomType{value: function}, %IR.ListType{data: args}] ->
        [{module, function, length(args)}]

      _not_written_out ->
        []
    end
  end

  # The index of the parameter the given expression is, or nil. IR read from a BEAM gives each
  # binding of a variable its own version, so a variable with a parameter's name and version is that
  # parameter's value. IR built from a code string has no versions, and such a variable is taken for
  # anything.
  defp param_index(%IR.Variable{version: nil}, _params), do: nil

  defp param_index(%IR.Variable{name: name, version: version}, params) do
    Enum.find_index(params, &match?(%IR.Variable{name: ^name, version: ^version}, &1))
  end

  defp param_index(_expr, _params), do: nil
end
