defmodule Hologram.Compiler.DynamicCallGate do
  @moduledoc false

  # Decides, from the dynamic calls a page's client code reaches (see
  # Hologram.Compiler.DynamicCallSites), which reflection functions the page can call. A call on a
  # named module gives the call graph an edge to the function it calls, so a reflection function
  # the graph cannot see runs on the client only through a dynamic call: the page's own, or the
  # runtime's, which every page loads.
  #
  # A dynamic call on a module that is the calling function's parameter opens its reflection
  # function only when some caller can pass that parameter something other than a module written in
  # the code. The callers are followed up the reached functions: a caller passing an atom it names
  # keeps the call closed, one passing its own parameter is followed in turn, and one passing
  # anything else opens it. Anything the walk cannot see opens it too: an entry (a function the
  # runtime's JavaScript calls, one of a struct's protocol implementation the runtime dispatches to,
  # or an exception's message/1 the runtime calls), a function no reached function calls, a module
  # vertex among the callers (the runtime calls a component's functions), and a caller whose code
  # shows no call that names the function (a capture, a protocol dispatch, a call the graph was given
  # by hand). With pausable execution on, a child spec that names the function as its start function,
  # such as `%{id: 1, start: {Worker, :start_link, [x]}}`, is such a call too, with the args in the
  # spec (see Hologram.Compiler.DynamicCallSites.child_start_args/2), and so is a start function
  # written anywhere else, like in a variable or in the args of a helper that builds the child spec,
  # when its name starts with "start" (see Hologram.Compiler.OtpChildren). A supervisor can add args to
  # the ones in the spec, so it's a call of the function of the same name with more parameters too, and
  # there each argument can be anything, which opens. A function that runs only on the server, like a
  # page's init/3, is an exception, as in the graph: only a start with exactly as many written args as
  # it takes is a call of it. With it off, the graph has no edge for them, so none is read: it would
  # explain an edge that comes from something else.
  #
  # A call that names its function but gives the graph no edge to it, such as `mod.build(x)` or
  # `spawn_link(mod, :build, [x])`, is an indirect call (see
  # Hologram.Compiler.DynamicCallSites.list_indirect_calls/1). With pausable execution on, so is the
  # start function of a child spec that isn't written out, such as `{mod, :start_link, [x]}`, and one
  # written anywhere else without its args list, such as `child(Worker, :start_link, args)` (see
  # Hologram.Compiler.DynamicCallSites.list_indirect_child_starts/1). When the callers the graph has
  # keep a call closed, the reached indirect calls that can land on the function are followed too:
  # those with its name and arity, or with an argument list the code does not write out, on its module
  # or on one the code does not name. Such a call may never run the function, so following it can open
  # more than the page needs.
  #
  # A call whose function name the code does not write out, such as `apply(mod, fun, [x])`, is followed
  # too when it can land on the function and is in a caller that also has a call that names it (see
  # Hologram.Compiler.DynamicCallSites.possible_call_args/3). So is a child spec whose start function
  # doesn't write out its module or its name, or isn't written out at all (see
  # Hologram.Compiler.DynamicCallSites.possible_child_start_args/2), and a call that might be one of a
  # function that runs the one its args name, such as `mod.spawn_link(Worker, :build, [x])` (see
  # Hologram.Compiler.MFARunners.might_run?/3). It can open the call, but it never closes it on its
  # own: it may run another function, so it does not explain the caller's edge, and a caller with no
  # other call opens. Some callers stay unseen: such a call in a function that isn't a caller of the
  # function otherwise, and a call an Erlang module makes on a module it does not name
  # (`Mod:build(X)`). A function only they call opens, as one no reached function calls, but when it
  # has another caller too, that one alone decides.
  #
  # Some calls through a function value stay unseen too: one of a function made from a module and a
  # name by a call that is itself indirect, and what a function that runs another one runs when it's
  # called as a value, unless the caller captures it with `&`. So do some starts: a start tuple whose
  # module or function is held in a variable, or whose function has a name that doesn't start with
  # "start", when it's outside the place of one in a child spec, like in
  # `Map.put(spec, :start, {mod, :start_link, [x]})`, and a module, a function and args given to a
  # helper when the same holds for the module or the function, or when the helper isn't a local
  # function and the args aren't a written list or are a keyword list. A caller with no other call that
  # names the function opens, but next to one, such as a child spec that is written out, that one alone
  # decides.
  #
  # The reach a page is judged by includes the protocol implementations for the struct types it can
  # hold, and when its client code calls Exception.message/1, the message/1 of the exceptions among
  # them. Both ship in those types' chunks and not in the page's bundle (see
  # Hologram.Compiler.CallGraph.list_page_mfas/5). An exception is not followed on a page that only
  # re-raises it, or where only a struct's protocol implementation calls Exception.message/1. Nor is
  # one that only a broadcast brings to the page, unless it has a protocol implementation: the held
  # types below leave it out.
  #
  # The gate only decides what a page's bundle lists, for the types the page's own code and server
  # callbacks name. A schema only broadcasting code names is not among them: the reflection functions
  # client code can call on it ship in the schema's own chunk, like those of every Ecto schema (see
  # Hologram.Compiler.CallGraph.add_chunk_reflection_mfas/6). When some page's client code calls
  # Exception.message/1, that listing also follows exceptions the page's own code doesn't name, the ones
  # with no protocol implementation included: every one the app itself defines, and a dependency's when
  # the runtime's code, a server callback of its components, or the code that calls a broadcast
  # function names it, or code any of these reaches.
  #
  # The graph of a module built from its BEAM file (see beam_elixir_modules in
  # Hologram.Compiler.CallGraph) holds what erlc made of the code, while the arguments are read from
  # the module's IR. A function erlc inlined into its caller has no edge from that caller, so the
  # callers the IR shows are followed too, when their code runs, and a caller's code is read with
  # that of the functions inlined into it, whose calls are edges of the caller. An anonymous
  # function or a comprehension is a function of its own there, so the function it was written in is
  # read instead.

  alias Hologram.Commons.PLT
  alias Hologram.Compiler
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.Digraph
  alias Hologram.Compiler.DynamicCallSites
  alias Hologram.Compiler.IR
  alias Hologram.Reflection

  # What the gate is given besides the page's reach: what the runtime's own dynamic calls open and
  # its indirect calls (see Hologram.Compiler.CallGraph.runtime_dynamic_calls/3), the IR PLT the
  # callers' code is read from, where a module it does not hold yet is put once read, and the Elixir
  # modules the graph holds from their BEAM files. The held types are the struct types with a protocol
  # implementation that any page can hold whatever its own code names. The page's reach is walked with
  # them (see Hologram.Compiler.CallGraph.list_page_mfas/5). pausable_execution? is the setting the
  # graph was built with, which decides whether start functions count.
  @type t :: %{
          beam_elixir_modules: CallGraph.beam_elixir_modules(),
          held_types: MapSet.t(module),
          ir_plt: PLT.t(),
          pausable_execution?: boolean,
          runtime: CallGraph.runtime_dynamic_calls()
        }

  # What runtime_dynamic_calls/5 returns. The call graph adds the struct implementations and the
  # callers of Exception.message/1 to it.
  @type runtime_calls :: %{
          exposed: %{{mfa, non_neg_integer} => MapSet.t({atom, arity})},
          indirect_calls: [DynamicCallSites.indirect_call()],
          open: MapSet.t({atom, arity}),
          page_callers: %{mfa => [CallGraph.vertex()]}
        }

  # The literal empty `MapSet.new()` a resolution starts from reads as concrete and won't unify with
  # the opaque `MapSet.t()` the visited parameters are put into (see the same note in CallGraph).
  @dialyzer {:no_opaque, [{:resolve_exposed, 5}, {:resolve_site, 4}]}

  @doc """
  Returns the reflection functions, as `{name, arity}` tuples, that the given gate opens for code
  that reaches the given vertices from the given entries (the functions called from outside the
  graph, with arguments the graph cannot see): those a dynamic call among the vertices makes on a
  module that is not its function's parameter, those a dynamic call makes on a parameter some
  caller can pass anything else than a module written in the code, those the runtime opens, and
  those of a runtime function's closed dynamic call that a reached caller of the runtime function
  can open (see runtime_dynamic_calls/5). With no gate, every reflection function is open, which is
  what the compiler did before it had one.

  The callers of a function are the reached ones the graph has. In a module the gate says was built
  from its BEAM file, they are also the ones its IR shows whose code runs, though the graph lacks
  the call: erlc inlined the function into them, or inlined them into their own callers. When those
  keep a call closed, the indirect calls among the vertices, and the runtime's, that can land on the
  function are followed as well.
  """
  @spec open_functions(Digraph.t(), Enumerable.t(CallGraph.vertex()), [mfa], t | nil) ::
          MapSet.t({atom, arity})
  def open_functions(graph, reached_vertices, entries, gate)

  def open_functions(_graph, _reached_vertices, _entries, nil) do
    MapSet.new(DynamicCallSites.reflection_functions())
  end

  def open_functions(graph, reached_vertices, entries, gate) do
    %{
      exposed: exposed,
      indirect_calls: runtime_indirect_calls,
      open: runtime_open,
      page_callers: page_callers
    } = gate.runtime

    context = %{
      beam_elixir_modules: gate.beam_elixir_modules,
      entries: MapSet.new(entries),
      graph: graph,
      indirect_calls: index_indirect_calls(reached_vertices, runtime_indirect_calls),
      ir_plt: gate.ir_plt,
      module_callers?: false,
      pausable_execution?: gate.pausable_execution?,
      reached: MapSet.new(reached_vertices)
    }

    {open, beam_modules} =
      Enum.reduce(reached_vertices, {runtime_open, %{}}, fn
        {:dynamic_call, function, name, arity, kind}, {open, beam_modules} ->
          {result, new_beam_modules} = resolve_site(kind, function, context, beam_modules)
          {put_when_open(open, result, [{name, arity}]), new_beam_modules}

        _vertex, acc ->
          acc
      end)

    {all_open, _beam_modules} =
      Enum.reduce(exposed, {open, beam_modules}, fn
        {{function, index}, functions}, {open, beam_modules} ->
          {result, new_beam_modules} =
            resolve_exposed(function, index, page_callers, context, beam_modules)

          {put_when_open(open, result, functions), new_beam_modules}
      end)

    all_open
  end

  @doc """
  Returns what the runtime's own dynamic calls open for every page, and the runtime's indirect
  calls, from the graph that still holds the runtime's MFAs, the MFAs, the IR PLT the callers' code
  is read from, the Elixir modules the graph holds from their BEAM files, whose functions' callers
  are found as in open_functions/4, and whether the graph was built with pausable execution on:

    * `:indirect_calls` - the indirect calls of the runtime's functions, each once, sorted, which
      can land on a page's function. A runtime function's parameter counts as `:other` in them,
      since the pages graph lacks the runtime's callers, which decide what it holds.
    * `:open` - the reflection functions, as `{name, arity}` tuples, that a runtime function's
      dynamic call opens, followed up the runtime's own functions from the runtime's entries.
    * `:exposed` - for a dynamic call on a parameter that the runtime's own callers keep closed,
      each `{function, index}` its closed chain went through, with the reflection functions the
      call would open: page code can call those functions too, with arguments of its own.
    * `:page_callers` - the callers of each exposed function that are not runtime MFAs, taken
      here because the pages graph has the runtime's MFAs and their edges taken out.
  """
  @spec runtime_dynamic_calls(
          Digraph.t(),
          [mfa],
          PLT.t(),
          CallGraph.beam_elixir_modules(),
          boolean
        ) :: runtime_calls
  def runtime_dynamic_calls(
        graph,
        runtime_mfas,
        ir_plt,
        beam_elixir_modules,
        pausable_execution?
      ) do
    runtime = MapSet.new(runtime_mfas)

    callees =
      for mfa <- runtime_mfas, {_mfa, callee} <- Digraph.outgoing_edges(graph, mfa), do: callee

    context = %{
      beam_elixir_modules: beam_elixir_modules,
      entries: MapSet.new(CallGraph.list_runtime_entry_mfas()),
      graph: graph,
      indirect_calls: index_indirect_calls(callees, []),
      ir_plt: ir_plt,
      module_callers?: true,
      pausable_execution?: pausable_execution?,
      reached: runtime
    }

    sites =
      for {:dynamic_call, function, name, arity, kind} <- callees do
        {function, {name, arity}, kind}
      end

    {exposed, open, _beam_modules} =
      Enum.reduce(sites, {%{}, MapSet.new(), %{}}, fn
        {function, reflection_function, kind}, {exposed, open, beam_modules} ->
          case resolve_site(kind, function, context, beam_modules) do
            {:open, new_beam_modules} ->
              {exposed, MapSet.put(open, reflection_function), new_beam_modules}

            {{:closed, visited}, new_beam_modules} ->
              {expose(exposed, visited, reflection_function), open, new_beam_modules}
          end
      end)

    page_callers =
      exposed
      |> Map.keys()
      |> Enum.map(fn {function, _index} -> function end)
      |> Enum.uniq()
      |> Map.new(&{&1, non_runtime_callers(graph, &1, runtime)})

    %{
      exposed: exposed,
      indirect_calls: indirect_calls_without_params(callees),
      open: open,
      page_callers: page_callers
    }
  end

  # What the callers of a module built from its BEAM file are found with, taken from its IR:
  #
  #   * :callers - the functions whose code runs that call each function with a local call
  #   * :clauses - the clauses of each function, grouped once, since many functions can be read
  #   * :inlined - the functions each function calls with a local call and may hold inlined
  #
  # A reached function with no edge to a function it calls holds it inlined. The edges of one that
  # isn't reached say nothing about the copy of its code in the caller it was inlined into, so there
  # every call is taken for an inlined one. So is a call of a function whose edges were taken out of
  # the graph, like a runtime function on the pages graph, which can open more than the page needs.
  defp beam_module(module, context) do
    ir_callers = ir_local_callers(module, context.ir_plt)

    inlined =
      for {callee, callers} <- ir_callers,
          caller <- callers,
          not (MapSet.member?(context.reached, caller) and
                 Digraph.has_edge?(context.graph, caller, callee)),
          reduce: %{} do
        acc -> Map.update(acc, caller, [callee], &[callee | &1])
      end

    live =
      ir_callers
      |> Enum.flat_map(fn {_callee, callers} -> callers end)
      |> Enum.filter(&MapSet.member?(context.reached, &1))
      |> with_inlined(inlined)

    callers =
      Map.new(ir_callers, fn {callee, callers} ->
        {callee, Enum.filter(callers, &MapSet.member?(live, &1))}
      end)

    %{callers: callers, clauses: module_clauses(module, context.ir_plt), inlined: inlined}
  end

  # The kinds of the argument at the index in the calls the given function lists in a clause, each with
  # the function the clause is of.
  defp call_arg_kinds(code_functions, index, list_calls) do
    for {code_function, clauses} <- code_functions,
        clause <- clauses,
        args <- list_calls.(clause) do
      {arg_kind, _ir} = Enum.at(args, index)
      {code_function, arg_kind}
    end
  end

  # The callers of a function whose arguments decide what its parameters hold: the reached ones the
  # graph has, and in a module built from its BEAM file, those its IR shows whose code runs. The
  # caller in a gated call (see CallGraph.gated_call_vertex/3) is the function that makes it.
  defp callers({module, _name, _arity} = function, context, state) do
    graph_callers =
      for {vertex, _function} <- Digraph.incoming_edges(context.graph, function),
          caller = CallGraph.calling_vertex(vertex),
          reached_caller?(caller, context) do
        caller
      end

    if CallGraph.beam_elixir_module?(context.beam_elixir_modules, module) do
      new_state = put_beam_module(state, module, context)
      ir_callers = Map.get(new_state.beam_modules[module].callers, function, [])

      {Enum.uniq(graph_callers ++ ir_callers), new_state}
    else
      {graph_callers, state}
    end
  end

  # The clauses of the given function, read from its module's IR, or none when the module has no IR
  # (an Erlang module) or does not define the function.
  defp clauses({module, function, arity}, ir_plt) do
    with {:ok, module_def} <- module_ir(module, ir_plt),
         {_key, {_visibility, clauses}} <-
           module_def
           |> IR.aggregate_module_funs()
           |> List.keyfind({function, arity}, 0) do
      clauses
    else
      _no_clauses -> []
    end
  end

  # The functions the caller's code is written in, with their clauses. In a module built from its
  # BEAM file that is the caller, or the function an anonymous function or a comprehension was
  # written in, with every function inlined into it. In any other module it's the caller alone.
  defp code_functions({module, _name, _arity} = caller, context, state) do
    if CallGraph.beam_elixir_module?(context.beam_elixir_modules, module) do
      new_state = put_beam_module(state, module, context)

      %{clauses: clauses, inlined: inlined} = new_state.beam_modules[module]

      functions =
        for function <- with_inlined([CallGraph.enclosing_function(caller)], inlined) do
          {function, Map.get(clauses, function, [])}
        end

      {functions, new_state}
    else
      {[{caller, clauses(caller, context.ir_plt)}], state}
    end
  end

  defp expose(exposed, visited, reflection_function) do
    Enum.reduce(visited, exposed, fn param, acc ->
      Map.update(
        acc,
        param,
        MapSet.new([reflection_function]),
        &MapSet.put(&1, reflection_function)
      )
    end)
  end

  # Stops a reduction over callers or calls at the first one that opens.
  defp halt_when_open({:open, _state} = open), do: {:halt, open}
  defp halt_when_open(closed), do: {:cont, closed}

  # The indirect calls among the given vertices and the given ones of the runtime, by the name and
  # the arity they call, which is nil when the code does not show it. The caller of a runtime's call
  # is nil: none of its arguments is a parameter (see runtime_dynamic_calls/5), so none needs it.
  defp index_indirect_calls(vertices, runtime_indirect_calls) do
    runtime_index =
      Enum.group_by(
        runtime_indirect_calls,
        fn {{_module, name, arity}, _arg_kinds} -> {name, arity} end,
        fn {{module, _name, _arity}, arg_kinds} -> {module, nil, arg_kinds} end
      )

    Enum.reduce(vertices, runtime_index, fn
      {:indirect_call, caller, {module, name, arity}, arg_kinds}, acc ->
        call = {module, caller, arg_kinds}
        Map.update(acc, {name, arity}, [call], &[call | &1])

      _vertex, acc ->
        acc
    end)
  end

  # The indirect calls that can land on the given function.
  defp indirect_calls({module, name, arity}, context) do
    for key <- [{name, arity}, {name, nil}],
        {target_module, _caller, _arg_kinds} = call <- Map.get(context.indirect_calls, key, []),
        target_module in [nil, module] do
      call
    end
  end

  # The indirect calls among the given vertices, each once, sorted, with every argument that is the
  # caller's parameter taken for `:other`.
  defp indirect_calls_without_params(vertices) do
    indirect_calls =
      for {:indirect_call, _caller, target, arg_kinds} <- vertices, uniq: true do
        {target, arg_kinds && Enum.map(arg_kinds, &without_param/1)}
      end

    Enum.sort(indirect_calls)
  end

  # The functions of the module that call each of its functions with a local call, each once.
  defp ir_local_callers(module, ir_plt) do
    case module_ir(module, ir_plt) do
      {:ok, module_def} ->
        function_defs =
          for %IR.FunctionDefinition{} = expr <- module_def.body.expressions, do: expr

        function_defs
        |> CallGraph.ir_local_callers()
        |> Map.new(fn {callee, callers} ->
          {to_mfa(module, callee), for(caller <- callers, uniq: true, do: to_mfa(module, caller))}
        end)

      :error ->
        %{}
    end
  end

  # The calls in the given clause that name the function, those of its start functions included when
  # they count.
  defp list_named_calls(clause, module, function, context) do
    child_starts =
      if context.pausable_execution?,
        do: DynamicCallSites.child_start_args(clause, function),
        else: []

    DynamicCallSites.call_args(clause, module, function) ++ child_starts
  end

  # Like list_named_calls/4, for the calls that only might run the function.
  defp list_possible_calls(clause, module, function, context) do
    child_starts =
      if context.pausable_execution?,
        do: DynamicCallSites.possible_child_start_args(clause, function),
        else: []

    DynamicCallSites.possible_call_args(clause, module, function) ++ child_starts
  end

  # The clauses of each function of the module, read from its IR.
  defp module_clauses(module, ir_plt) do
    case module_ir(module, ir_plt) do
      {:ok, module_def} ->
        module_def
        |> IR.aggregate_module_funs()
        |> Map.new(fn {function, {_visibility, clauses}} ->
          {to_mfa(module, function), clauses}
        end)

      :error ->
        %{}
    end
  end

  # Builds a module's IR the way the compile task does (see Hologram.Compiler.build_ir_plt/1), so that
  # in an umbrella a module still loaded from a consolidated beam the code reloader deleted is read
  # from its object code, and a module with no beam is left out.
  defp module_ir(module, ir_plt) do
    with :error <- PLT.get(ir_plt, module) do
      if Reflection.elixir_module?(module) do
        Compiler.build_missing_ir!(ir_plt, [module])
      end

      PLT.get(ir_plt, module)
    end
  end

  defp non_runtime_callers(graph, function, runtime) do
    for {vertex, _function} <- Digraph.incoming_edges(graph, function),
        caller = CallGraph.calling_vertex(vertex),
        not MapSet.member?(runtime, caller) do
      caller
    end
    |> Enum.sort()
  end

  defp put_beam_module(state, module, context) do
    beam_modules =
      Map.put_new_lazy(state.beam_modules, module, fn -> beam_module(module, context) end)

    %{state | beam_modules: beam_modules}
  end

  defp put_when_open(open, :open, functions), do: Enum.into(functions, open)
  defp put_when_open(open, {:closed, _visited}, _functions), do: open

  # The runtime's reached set holds its MFAs only, so there a module vertex or an OTP vertex among the
  # callers is taken whether or not the runtime reaches it: the runtime calls a component's or an
  # exception's functions through the first, and OTP calls child_spec/1 and the server callbacks
  # through the second, with arguments the walk cannot see. One that only a page reaches, or that
  # nothing does, then opens the call for every page, which ships more than the page needs but never
  # less.
  defp reached_caller?(caller, context) do
    MapSet.member?(context.reached, caller) or
      (context.module_callers? and (is_atom(caller) or CallGraph.otp_vertex?(caller)))
  end

  defp resolve_argument(:literal, _caller, _context, state), do: {:closed, state}

  defp resolve_argument({:param, caller_index}, caller, context, state) do
    resolve_param(caller, caller_index, context, state)
  end

  # Anything else than an atom written in the code or the caller's own parameter opens.
  defp resolve_argument(:other, _caller, _context, state), do: {:open, state}

  defp resolve_caller({module, _name, _arity} = caller, function, index, context, state) do
    {code_functions, new_state} = code_functions(caller, context, state)

    named_calls =
      call_arg_kinds(code_functions, index, &list_named_calls(&1, module, function, context))

    possible_calls =
      call_arg_kinds(code_functions, index, &list_possible_calls(&1, module, function, context))

    # A call that only might run the function doesn't explain why the graph has this caller.
    if named_calls == [] do
      {:open, new_state}
    else
      calls = named_calls ++ possible_calls

      Enum.reduce_while(calls, {:closed, new_state}, fn {code_function, arg_kind},
                                                        {:closed, acc} ->
        arg_kind
        |> resolve_argument(code_function, context, acc)
        |> halt_when_open()
      end)
    end
  end

  defp resolve_caller(_module_vertex, _function, _index, _context, state), do: {:open, state}

  defp resolve_callers(callers, function, index, context, state) do
    Enum.reduce_while(callers, {:closed, state}, fn caller, {:closed, acc} ->
      caller
      |> resolve_caller(function, index, context, acc)
      |> halt_when_open()
    end)
  end

  # A runtime function's closed dynamic call opens for a page when one of the page's reached
  # functions calls the runtime function with an argument that opens it. The runtime's own callers
  # were followed already, so a page that reaches no such caller leaves it closed. So were the
  # runtime's own indirect calls, with what their arguments really are, so only the page's count
  # here: the runtime's hold `:other` for a parameter, and would open the call for every page.
  defp resolve_exposed(function, index, page_callers, context, beam_modules) do
    page_indirect_calls =
      for {_module, caller, _arg_kinds} = call <- indirect_calls(function, context),
          caller != nil do
        call
      end

    page_callers
    |> Map.fetch!(function)
    |> Enum.filter(&MapSet.member?(context.reached, &1))
    |> resolve_callers(function, index, context, start_state(beam_modules))
    |> resolve_indirect_calls(page_indirect_calls, index, context)
    |> split_state()
  end

  # An indirect call whose arguments are not known opens.
  defp resolve_indirect_call({_module, _caller, nil}, _index, _context, state), do: {:open, state}

  defp resolve_indirect_call({_module, caller, arg_kinds}, index, context, state) do
    arg_kinds
    |> Enum.at(index)
    |> resolve_argument(caller, context, state)
  end

  # Follows the indirect calls when the callers the graph has, whose result is given, opened nothing.
  defp resolve_indirect_calls({:open, _state} = open, _indirect_calls, _index, _context), do: open

  defp resolve_indirect_calls({:closed, _state} = closed, indirect_calls, index, context) do
    Enum.reduce_while(indirect_calls, closed, fn indirect_call, {:closed, acc} ->
      indirect_call
      |> resolve_indirect_call(index, context, acc)
      |> halt_when_open()
    end)
  end

  # Whether a parameter can hold anything else than a module written in the code, with the
  # parameters visited so far: a visited parameter is closed here, since the first result that
  # opens ends the resolution, so one visited before either closed or is being followed further up
  # this chain, where its other callers decide.
  defp resolve_param(function, index, context, state) do
    cond do
      MapSet.member?(state.visited, {function, index}) ->
        {:closed, state}

      MapSet.member?(context.entries, function) ->
        {:open, state}

      true ->
        visited_state = %{state | visited: MapSet.put(state.visited, {function, index})}

        case callers(function, context, visited_state) do
          {[], new_state} ->
            {:open, new_state}

          {callers, new_state} ->
            callers
            |> resolve_callers(function, index, context, new_state)
            |> resolve_indirect_calls(indirect_calls(function, context), index, context)
        end
    end
  end

  # A call on a module that is not the function's parameter opens: the code does not say which
  # module it is. A call on a parameter is decided by what the function's callers pass.
  defp resolve_site(:open, _function, _context, beam_modules), do: {:open, beam_modules}

  defp resolve_site({:param, index}, function, context, beam_modules) do
    function
    |> resolve_param(index, context, start_state(beam_modules))
    |> split_state()
  end

  # What a finished resolution gives: whether it opens, with the parameters a closed one visited, and
  # the BEAM-built modules read so far for the next resolution.
  defp split_state({:open, state}), do: {:open, state.beam_modules}
  defp split_state({:closed, state}), do: {{:closed, state.visited}, state.beam_modules}

  # What a resolution carries along: the parameters it visited, and what was read of the BEAM-built
  # modules met so far (see beam_module/2), which the resolutions of one listing share, so that each
  # module is read once.
  defp start_state(beam_modules), do: %{beam_modules: beam_modules, visited: MapSet.new()}

  defp to_mfa(module, {name, arity}), do: {module, name, arity}

  # The given functions with every function inlined into them, whether directly or through another.
  defp with_inlined(functions, inlined),
    do: with_inlined(functions, inlined, MapSet.new(functions))

  defp with_inlined([], _inlined, visited), do: visited

  defp with_inlined([function | functions], inlined, visited) do
    new_functions =
      inlined
      |> Map.get(function, [])
      |> Enum.reject(&MapSet.member?(visited, &1))

    with_inlined(new_functions ++ functions, inlined, Enum.into(new_functions, visited))
  end

  defp without_param({:param, _index}), do: :other
  defp without_param(arg_kind), do: arg_kind
end
