defmodule Hologram.Compiler.DynamicCallSites do
  @moduledoc false

  # Finds the dynamic calls the compiler tracks: calls of a reflection function on a module the code
  # does not name, such as `mod.__changeset__()`. The reflection functions are Ecto's schema
  # reflection, __changeset__/0 and __schema__/1,2 (see reflection_functions/0); this has nothing to
  # do with Hologram.Reflection. A call on a named module needs no tracking: it gives the call graph
  # an edge to the function it calls. Neither does a call of a struct's __struct__/0,1: those load
  # with the struct type's chunks, wherever the module comes from (see
  # Hologram.Compiler.CallGraph.list_chunk_entries/2). Not every dynamic call is tracked: a call
  # whose function name is known only at runtime (`apply(mod, fun, args)` with a variable `fun`) or
  # whose function `:erlang.make_fun/3` makes on a module the code does not name is not, since the
  # call graph adds no edge for such calls and no function reached only that way is bundled,
  # reflection functions included.
  #
  # It also finds the indirect calls: calls that name their function but give the call graph no edge
  # to it, such as `mod.build(x)` (see list_indirect_calls/1). Such a call can pass a value to a
  # function whose callers the graph knows only in part. The start function of a child spec, such as
  # `%{id: 1, start: {mod, :start_link, [x]}}`, is one too when the module or the args list isn't
  # written out, and so is one written outside a child spec that names its module and function but not
  # its args list, when the function's name starts with "start" (see list_indirect_child_starts/1 and
  # Hologram.Compiler.OtpChildren). One that names its module but not its args list has edges, but only
  # up to the highest arity a start function is expected to have (see
  # Hologram.Compiler.OtpChildren.start_arities/3). A supervisor can add args to the ones a start
  # function is written with, so each start function also makes a call for every higher arity it can get
  # that way, except one that runs only on the server, like a page's init/3.
  #
  # And it finds the functions named by the calls of the functions in Hologram.Compiler.MFARunners,
  # like a spawn, with everything written out, and the ones those run in turn, which the call graph
  # has edges to (see list_named_targets/1).
  #
  # Hologram.Compiler.LibraryIR keeps the bodies of only the functions whose code can hold what is found
  # here, so finding something new may need a change there.

  import Hologram.Compiler.MFARunners, only: [is_mfa_runner: 3]

  alias Hologram.Compiler.IR
  alias Hologram.Compiler.MFARunners
  alias Hologram.Compiler.OtpChildren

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
  module written in the code, a local call when the callee is a function of the clause's module,
  or an apply/3 or a call of a function that runs the one its arguments name, like a spawn (see
  `Hologram.Compiler.MFARunners`), with the module, the function and the argument list written
  out, also when it takes them in a tuple. An `:erlang.make_fun/3` with the module, the function
  and the arity written out counts as a call too, one whose arguments are all `:other`, since the
  function it makes can be called with anything. The ones that don't have everything written out are
  left to `list_indirect_calls/1` when they name the function, and to `possible_call_args/3` when they
  don't.

  An apply/3 of a function that runs the one its arguments name, such as
  `apply(:proc_lib, :spawn_link, [MyModule, :run, [x]])`, counts like a direct call of that function,
  and so does what any such function runs in turn, to any depth, while everything is written out, like
  in `spawn(:proc_lib, :spawn_link, [MyModule, :run, [x]])`.

  An argument is `:literal` when it is an atom written in the code, `{:param, index}` when it is the
  clause's parameter at that index, and `:other` otherwise. A call in an anonymous function keeps its
  arguments' kinds, since a closure sees the value its enclosing function was given. An argument the
  code doesn't show is `:other`, with a variable that has no name as its IR: one the called function
  puts in front of the list, like the state in `Agent.get/4`, and each one of a made function.
  """
  @spec call_args(IR.FunctionClause.t(), module, mfa) :: [[{arg_kind, IR.t()}]]
  def call_args(clause, module, callee), do: call_args(clause, module, callee, :named)

  @doc """
  Lists the calls of the given function that the start functions in the given clause, those of its
  child specs and the ones written anywhere else a supervisor can get them from, make, in the form of
  `call_args/3`: the start functions that write out its module and name, and the calls named that way
  by a start function that runs them, like `:proc_lib.start_link/3` (see
  `Hologram.Compiler.OtpChildren.list_start_calls/1`). When the args list isn't written out, the call
  counts whatever the function's arity is, and its arguments are all `:other`.

  A supervisor can add args before or after the written ones, so a start function with fewer args than
  the given function takes counts too, up to the highest arity of a start function (see
  `Hologram.Compiler.OtpChildren.start_arities/3`). The code doesn't show which argument is which then,
  so they are all `:other`. A function that a start function runs gets no added args.

  A function that runs only on the server, like a page's `init/3`, is an exception: a start function
  counts for it only with exactly as many written args as it takes, as in the call graph (see
  `Hologram.Compiler.OtpChildren.server_only_arities/2`). One with such an arity whose args list isn't
  written out counts for its other arities only up to the highest one of a start function.

  A child spec passes the args only once a supervisor starts the child, which counts only with pausable
  execution on, so these are apart from the calls the clause itself makes.
  """
  @spec child_start_args(IR.FunctionClause.t(), mfa) :: [[{arg_kind, IR.t()}]]
  def child_start_args(clause, callee), do: child_start_args(clause, callee, :named)

  @doc """
  Lists the calls in the given clause of a function of the given module that only might run the given
  function, since the code doesn't show which function they run, in the form of `call_args/3`. They
  are an apply/3, a call of a function that runs the one its arguments name and an
  `:erlang.make_fun/3` whose function is not an atom written in the code, like one held in a
  variable. Such a call is listed when it can run the callee: its module is the callee's or not
  written out, and so is its arity. A call that takes its target in a tuple, or a list of them, can
  run any function when the tuple or the list isn't written out (see
  `Hologram.Compiler.MFARunners.possible_calls/3`).

  So can a call that might be one of a function that runs the one its arguments name, when its module,
  its function or its argument list isn't written out, such as `mod.spawn_link(MyModule, :run, [x])`
  (see `Hologram.Compiler.MFARunners.might_run?/3`). What such a function runs is listed too when it's
  itself run by an apply/3 or by another such function, with the module, the function or the argument
  list it names not written out, like in `spawn(:proc_lib, :spawn_link, [mod, :run, [x]])`.

  The arguments of a call whose argument list is not written out are all `:other`. The call can be
  one of another function, or one the call graph has no edge for, so it doesn't explain why the call
  graph has an edge to the callee.
  """
  @spec possible_call_args(IR.FunctionClause.t(), module, mfa) :: [[{arg_kind, IR.t()}]]
  def possible_call_args(clause, module, callee), do: call_args(clause, module, callee, :possible)

  @doc """
  Lists the calls that the start functions in the given clause make and that only might run the given
  function, in the form of `call_args/3`: those of `child_start_args/2` whose module or function isn't
  written out, when they can run the callee, and each start that isn't written out at all, which can run
  any function. Like those of `possible_call_args/3`, they don't explain why the call graph has an edge
  to the callee.
  """
  @spec possible_child_start_args(IR.FunctionClause.t(), mfa) :: [[{arg_kind, IR.t()}]]
  def possible_child_start_args(clause, callee), do: child_start_args(clause, callee, :possible)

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

  A function that an apply/3 or a call of a function in `Hologram.Compiler.MFARunners` runs can run a
  reflection function in turn, like in `spawn(:timer, :tc, [mod, :__changeset__, []])`. Such calls are
  listed too, to any depth.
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
  code does not name, an apply/3 or a call of a function that runs the one its arguments name,
  like a spawn (see `Hologram.Compiler.MFARunners`), that names the function but not the module or
  that has no argument list written out, and an `:erlang.make_fun/3` that names the function with
  the module, the arity or both not written out. The kinds of the arguments are those of
  call_args/3, and nil when the argument list is not written out or the call only makes a function.
  A call with no arguments and a call whose arguments are all `:literal` are not listed, since
  neither can pass a function a module the code does not name.

  What a function that an apply/3 or a call of a function in `Hologram.Compiler.MFARunners` names runs
  in turn is listed by the same rules, to any depth, like `mod.build/1` in
  `spawn(:timer, :tc, [mod, :build, [x]])`.
  """
  @spec list_indirect_calls(IR.FunctionClause.t()) :: [indirect_call]
  def list_indirect_calls(%IR.FunctionClause{params: params, guards: guards, body: body}) do
    [guards, body]
    |> collect_indirect_calls(params, [])
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  Lists the indirect calls that the start functions in the given function clause make, each once,
  sorted: the start functions that name their function but not their module, or that have no args list
  written out, and the functions named that way by a start function that runs them, like
  `:proc_lib.start_link/3` (see `Hologram.Compiler.OtpChildren.list_start_calls/1`). The rules are
  those of `list_indirect_calls/1`: a start with no args or only `:literal` ones isn't listed with the
  arity it's written with. A start function on a module the code doesn't name, with its args list written
  out, is listed also with each higher arity that args a supervisor adds can give it, with all arguments
  `:other`. One on a named module isn't, since it gives the call graph an edge for each of them.

  The arities of a function that runs only on the server, like a page's `init/3`, are an exception (see
  `Hologram.Compiler.OtpChildren.server_only_arities/2`): a start counts for one only with exactly that
  many args written out, so on a named module it gives the call graph no edge for it otherwise, and none
  is listed here either. When the args list of a function with such an arity isn't written out, a start
  on a module the code doesn't name is listed with each other arity it can have, and one on a named module
  isn't listed, since the call graph has an edge for each of these.

  A child spec passes the args only once a supervisor starts the child, which counts only with pausable
  execution on, so these are apart from the calls the clause itself makes.
  """
  @spec list_indirect_child_starts(IR.FunctionClause.t()) :: [indirect_call]
  def list_indirect_child_starts(%IR.FunctionClause{params: params} = clause) do
    clause
    |> OtpChildren.list_start_calls()
    |> Enum.flat_map(&possible_start_calls/1)
    |> Enum.reduce([], &add_named_indirect_call(&2, &1, params))
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  Lists the functions named by the calls in the given function clause that run the function their
  args name (see `Hologram.Compiler.MFARunners`), for the calls with the module, the function and the
  argument list written out, each once, sorted. When a named function runs the function its own args
  name, that one is listed too, and so on. So is what a function that an apply/3 names runs that way,
  but not the function the apply/3 itself names, since erlc makes a direct call of it. The arity counts
  the arguments put in front of the list, like the state in `Agent.get/4`. A call in an anonymous
  function counts too.
  """
  @spec list_named_targets(IR.FunctionClause.t()) :: [mfa]
  def list_named_targets(%IR.FunctionClause{body: body}) do
    body
    |> collect_named_targets([])
    |> Enum.uniq()
    |> Enum.sort()
  end

  # Adds the arguments of a call of the function the given IR names, with the call's certainty, when it
  # can run the callee. The arity and the arguments are nil when the code doesn't show them. A call that
  # names the function but not the rest is an indirect call (see list_indirect_calls/1).
  defp add_call(calls, module, function, arity, args, {_module, _name, callee_arity} = callee) do
    certainty = certainty(module, function, arity)

    if certainty != :indirect and can_run?(module, function, arity, callee) do
      [{certainty, args || arg_placeholders(callee_arity)} | calls]
    else
      calls
    end
  end

  # Adds the arguments of a call of the function with the given module and name when it's the callee.
  defp add_direct_call(calls, {module, function, args}, callee) do
    if {module, function, length(args)} == callee, do: [{:named, args} | calls], else: calls
  end

  # The call graph has an edge to the function an apply or a call of a function in
  # Hologram.Compiler.MFARunners with everything written out names. The latter's comes from
  # list_named_targets/1. A start function written out gets its edge from
  # Hologram.Compiler.OtpChildren.list/1.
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

  # The given call is one that Hologram.Compiler.MFARunners or an apply/3 names, or :unknown for one
  # that can run any function.
  defp add_named_call(calls, :unknown, {_module, _name, arity}) do
    [{:possible, arg_placeholders(arity)} | calls]
  end

  defp add_named_call(calls, {module, function, args, front_args}, callee) do
    {arity, all_args} = shown_args(args, front_args)
    add_call(calls, module, function, arity, all_args, callee)
  end

  # Adds the given call, which an apply/3 or a function in Hologram.Compiler.MFARunners makes, and the
  # ones it makes in turn, when they are indirect.
  defp add_named_indirect_calls(calls, call, params) do
    Enum.reduce([call | calls_run_by(call)], calls, &add_named_indirect_call(&2, &1, params))
  end

  # The given call is one that Hologram.Compiler.MFARunners, an apply/3 or a start tuple names.
  defp add_named_indirect_call(
         calls,
         {module, %IR.AtomType{value: function}, args, front_args},
         params
       ) do
    all_args = MFARunners.put_front_args(args, front_args)
    add_indirect_apply(calls, module, function, all_args, params)
  end

  defp add_named_indirect_call(calls, _unnamed_call, _params), do: calls

  # Adds the calls that the given call makes when it's one of a function that runs the function its args
  # name, and those that these make in turn, to any depth. The call graph has an edge to the function one
  # that is written out names (see Hologram.Compiler.MFARunners.named_functions/5), so that one is named:
  # the calls above it are written out too, since one that isn't gives only :unknown. Any other one is
  # only possible.
  defp add_run_calls(calls, call, callee) do
    call
    |> calls_run_by()
    |> Enum.reduce(calls, fn run_call, acc ->
      certainty = if written_out?(run_call), do: :named, else: :possible

      run_call
      |> shown_call(callee)
      |> Enum.map(fn {_certainty, call_args} -> {certainty, call_args} end)
      |> Enum.concat(acc)
    end)
  end

  defp add_site(sites, function, arity, module, params) do
    if {function, arity} in @reflection_functions do
      [{function, arity, kind(module, params)} | sites]
    else
      sites
    end
  end

  # Adds the reflection functions called by the given call, which an apply/3 or a function in
  # Hologram.Compiler.MFARunners makes, and by the ones it makes in turn.
  defp add_named_sites(sites, call, params) do
    Enum.reduce([call | calls_run_by(call)], sites, fn
      {module, %IR.AtomType{value: function}, args, front_args}, acc ->
        all_args = MFARunners.put_front_args(args, front_args)
        add_apply_sites(acc, module, function, all_args, params)

      _unnamed_call, acc ->
        acc
    end)
  end

  # An apply or a call of a function in Hologram.Compiler.MFARunners on a module the code does not
  # name calls the function on it.
  defp add_apply_sites(sites, %IR.AtomType{}, _function, _args, _params), do: sites

  defp add_apply_sites(sites, module, function, args, params) do
    function
    |> apply_arities(args)
    |> Enum.reduce(sites, &add_site(&2, function, &1, module, params))
  end

  # Such a call with an argument list written out calls the function with that many arguments; with
  # any other argument list, it can call the function with any arity it has.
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

  # Stand for arguments the code doesn't show: those a function in Hologram.Compiler.MFARunners puts
  # in front of the args list, those of an args list that isn't written out, those of a start function
  # that a supervisor adds args to, and those of a function made with make_fun/3. A variable with no
  # version is taken for anything.
  defp arg_placeholders(count), do: List.duplicate(%IR.Variable{}, count)

  # The calls that the given call makes when it's one of a function that runs the function its args name,
  # each followed by the ones it makes in turn, to any depth. One that can run any function is :unknown.
  defp calls_run_by(:unknown), do: []

  defp calls_run_by({module, function, args, front_args}) do
    module
    |> MFARunners.run_calls(function, MFARunners.put_front_args(args, front_args))
    |> Enum.flat_map(&[&1 | calls_run_by(&1)])
  end

  # The arguments of the calls of the callee that have the given certainty.
  defp call_args(
         %IR.FunctionClause{params: params, guards: guards, body: body},
         module,
         callee,
         certainty
       ) do
    calls = collect_calls([guards, body], module, callee, [])

    for {^certainty, args} <- Enum.reverse(calls) do
      Enum.map(args, &{arg_kind(&1, params), &1})
    end
  end

  defp can_name?(%IR.AtomType{value: value}, name), do: value == name
  defp can_name?(_expr, _name), do: true

  # Whether a call of the function the given IR names can run the callee: each part is the callee's or
  # one the code doesn't show, which is anything but an atom for the module and the function, and nil
  # for the arity. This goes by shape alone. A variable isn't followed to its value, which can also
  # come from a pattern, a guard or a case.
  defp can_run?(module, function, arity, {callee_module, callee_function, callee_arity}) do
    can_name?(module, callee_module) and can_name?(function, callee_function) and
      arity in [nil, callee_arity]
  end

  # The arguments of the start functions' calls that can run the callee and have the given certainty.
  defp child_start_args(%IR.FunctionClause{params: params} = clause, callee, certainty) do
    for start_call <- OtpChildren.list_start_calls(clause),
        call <- possible_start_calls(start_call),
        {^certainty, args} <- shown_call(call, callee) do
      Enum.map(args, &{arg_kind(&1, params), &1})
    end
  end

  # Whether a call of the function the given IR names is sure to be one of it, which takes everything
  # written out, or only possibly one, when the code doesn't show the function's name.
  defp certainty(%IR.AtomType{}, %IR.AtomType{}, arity) when arity != nil, do: :named
  defp certainty(_module, %IR.AtomType{}, _arity), do: :indirect
  defp certainty(_module, _function, _arity), do: :possible

  # The argument lists of the calls that name the callee and of those that might run it, each with
  # :named or :possible, the last found first.
  defp collect_calls(
         %IR.RemoteFunctionCall{
           module: %IR.AtomType{value: :erlang},
           function: :apply,
           args: [module, function, args]
         } = ir,
         clause_module,
         callee,
         calls
       ) do
    applied_call = {module, function, args, 0}

    new_calls =
      calls
      |> add_direct_call({:erlang, :apply, ir.args}, callee)
      |> add_named_call(applied_call, callee)
      |> add_run_calls(applied_call, callee)

    collect_calls(Map.from_struct(ir), clause_module, callee, new_calls)
  end

  defp collect_calls(
         %IR.RemoteFunctionCall{
           module: %IR.AtomType{value: :erlang},
           function: :make_fun,
           args: [module, function, arity]
         } = ir,
         clause_module,
         callee,
         calls
       ) do
    arity_value =
      case arity do
        %IR.IntegerType{value: value} -> value
        _arity -> nil
      end

    new_calls =
      calls
      |> add_direct_call({:erlang, :make_fun, ir.args}, callee)
      |> add_call(module, function, arity_value, nil, callee)

    collect_calls(Map.from_struct(ir), clause_module, callee, new_calls)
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
       when is_mfa_runner(caller_module, caller, length(caller_args)) do
    direct_calls = add_direct_call(calls, {caller_module, caller, caller_args}, callee)

    new_calls =
      caller_module
      |> MFARunners.possible_calls(caller, caller_args)
      |> Enum.reduce(direct_calls, fn named_call, acc ->
        acc
        |> add_named_call(named_call, callee)
        |> add_run_calls(named_call, callee)
      end)

    collect_calls(Map.from_struct(ir), clause_module, callee, new_calls)
  end

  # The module isn't written out, so the call may be one of a function that runs the function its args
  # name. When it names the callee itself, it's an indirect call (see list_indirect_calls/1).
  defp collect_calls(
         %IR.RemoteFunctionCall{module: %module_type{} = module, function: function, args: args} =
           ir,
         clause_module,
         callee,
         calls
       )
       when module_type != IR.AtomType do
    call = {module, %IR.AtomType{value: function}, %IR.ListType{data: args}, 0}

    collect_calls(
      Map.from_struct(ir),
      clause_module,
      callee,
      add_run_calls(calls, call, callee)
    )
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
    collect_calls(Map.from_struct(ir), clause_module, callee, [{:named, args} | calls])
  end

  defp collect_calls(
         %IR.LocalFunctionCall{function: function, args: args} = ir,
         module,
         {module, function, arity} = callee,
         calls
       )
       when length(args) == arity do
    collect_calls(Map.from_struct(ir), module, callee, [{:named, args} | calls])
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
           args: [module, %IR.AtomType{} = function, args]
         },
         params,
         calls
       ) do
    new_calls = add_named_indirect_calls(calls, {module, function, args, 0}, params)

    collect_indirect_calls([module, args], params, new_calls)
  end

  # The call graph has an edge to the function a make_fun/3 with everything written out names.
  defp collect_indirect_calls(
         %IR.RemoteFunctionCall{
           module: %IR.AtomType{value: :erlang},
           function: :make_fun,
           args: [%IR.AtomType{}, %IR.AtomType{}, %IR.IntegerType{}]
         },
         _params,
         calls
       ),
       do: calls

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
       when is_mfa_runner(caller_module, caller, length(caller_args)) do
    {named_calls, _other_args} = MFARunners.split_ir(caller_module, caller, caller_args)

    new_calls = Enum.reduce(named_calls, calls, &add_named_indirect_calls(&2, &1, params))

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

  # erlc makes a direct call of the function an apply/3 with everything written out names, so only what
  # that function runs in turn is a target.
  defp collect_named_targets(
         %IR.RemoteFunctionCall{
           module: %IR.AtomType{value: :erlang},
           function: :apply,
           args: [_module, _function, _args_list] = args
         },
         targets
       ) do
    {functions, _values} = MFARunners.named_functions_ir(:erlang, :apply, args)

    collect_named_targets(args, Enum.drop(functions, 1) ++ targets)
  end

  defp collect_named_targets(
         %IR.RemoteFunctionCall{
           module: %IR.AtomType{value: caller_module},
           function: caller,
           args: caller_args
         },
         targets
       )
       when is_mfa_runner(caller_module, caller, length(caller_args)) do
    {functions, _values} = MFARunners.named_functions_ir(caller_module, caller, caller_args)

    collect_named_targets(caller_args, functions ++ targets)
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
           args: [module, function, args] = apply_args
         },
         params,
         sites
       ) do
    new_sites = add_named_sites(sites, {module, function, args, 0}, params)

    collect_sites(apply_args, params, new_sites)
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
       when is_mfa_runner(caller_module, caller, length(caller_args)) do
    {named_calls, _other_args} = MFARunners.split_ir(caller_module, caller, caller_args)

    new_sites = Enum.reduce(named_calls, sites, &add_named_sites(&2, &1, params))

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

  # The index of the parameter the given expression is, or nil. IR read from a BEAM gives each
  # binding of a variable its own version, so a variable with a parameter's name and version is that
  # parameter's value. IR built from a code string has no versions, and such a variable is taken for
  # anything.
  defp param_index(%IR.Variable{version: nil}, _params), do: nil

  defp param_index(%IR.Variable{name: name, version: version}, params) do
    Enum.find_index(params, &match?(%IR.Variable{name: ^name, version: ^version}, &1))
  end

  defp param_index(_expr, _params), do: nil

  # The calls that a call listed by Hologram.Compiler.OtpChildren.list_start_calls/1 can be: the call
  # itself, and for a start function with its args list written out, one for each higher arity it can have
  # once a supervisor adds args. The added args can come before or after the written ones, so all the args
  # of such a call are ones the code doesn't show. An args list that isn't written out, or whose tail
  # isn't, already stands for any number of args, also for fewer than the ones written before the tail.
  # When the function has an arity that runs only on the server, which such a call must not stand for,
  # there is a call for each other arity instead.
  defp possible_start_calls({:start, {module, function, %IR.ListType{} = args, 0} = call}) do
    [_written_arity | higher_arities] = OtpChildren.start_arities(module, function, args)
    [call | start_calls_with_arities(module, function, higher_arities)]
  end

  defp possible_start_calls({:start, {module, function, args, 0} = call}) do
    case OtpChildren.server_only_arities(module, function) do
      [] ->
        [call]

      _server_only_arities ->
        arities = OtpChildren.start_arities(module, function, args)
        start_calls_with_arities(module, function, arities)
    end
  end

  defp possible_start_calls({_kind, call}), do: [call]
  defp possible_start_calls(:unknown), do: [:unknown]

  # The arity and the arguments of a call with the given args list, or nils when it isn't written out.
  defp shown_args(args, front_args) do
    case MFARunners.put_front_args(args, front_args) do
      %IR.ListType{data: all_args} -> {length(all_args), all_args}
      _args -> {nil, nil}
    end
  end

  # The certainty and the arguments of a call that a start function makes, or that a function in
  # Hologram.Compiler.MFARunners makes when it's called indirectly, in a list, which is empty when the
  # call can't run the callee. Unlike add_call/6, it keeps the calls that name the function but not the
  # rest, since a start function gives the call graph an edge for some of them. list_indirect_calls/1
  # lists the others too, except the ones with no args or only literal ones, which open nothing.
  defp shown_call(:unknown, {_module, _name, arity}) do
    [{:possible, arg_placeholders(arity)}]
  end

  defp shown_call(
         {module, function, args, front_args},
         {_module, _name, callee_arity} = callee
       ) do
    {arity, all_args} = shown_args(args, front_args)

    if can_run?(module, function, arity, callee) do
      [{shown_certainty(module, function), all_args || arg_placeholders(callee_arity)}]
    else
      []
    end
  end

  defp shown_certainty(%IR.AtomType{}, %IR.AtomType{}), do: :named
  defp shown_certainty(_module, _function), do: :possible

  # A call of the start function for each of the given arities, with args the code doesn't show.
  defp start_calls_with_arities(module, function, arities) do
    for arity <- arities do
      {module, function, %IR.ListType{data: arg_placeholders(arity)}, 0}
    end
  end

  # Whether the call has its module, its function and its args list written out.
  defp written_out?({%IR.AtomType{}, %IR.AtomType{}, %IR.ListType{}, _front_args}), do: true
  defp written_out?(_call), do: false
end
