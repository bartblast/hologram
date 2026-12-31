defmodule Hologram.Compiler.OtpChildren do
  @moduledoc false

  # Finds what the code gives a supervisor to start: a supervisor gets its children as data, a module,
  # a {module, arg} tuple or a child spec, so the code that lists a child calls no function of it.
  # A module is taken for a child only where one can be written, because naming a module that has
  # child_spec/1, like Task, for another reason must not bring its child spec to the page. So in a call
  # of a supervisor's function, only the argument that takes a child counts, not the supervisor to stop
  # or the module of a function to run. Data that only looks like a child is taken for one too.
  #
  # A module can also get to the supervisor through a variable, a branch or a function, like in
  # `cache = MyCache`, `if test?, do: FakeCache, else: Cache` or `def cache, do: MyCache`. None of them is
  # followed to where its value goes: the module is taken for a child by its place alone, so one that such
  # a place gives for another reason is taken too. That costs size only when the module has child_spec/1,
  # while a child that isn't found doesn't start. An argument of a local call is such a place, since the
  # function can put it in a list, but not one of a call of another module's function or of a function
  # value, where a module is mostly named for another reason, like in Agent.get(MyCache, fun). Nor is an
  # option or a value in a map, like in [name: MyCache], except under a :child_spec key.
  #
  # A module that the code starts a server with is found here too. The name of one written in Erlang is a
  # plain atom, which can mean anything, so it's taken for a module only where a server is started with
  # it. An Elixir module there doesn't have to declare its OTP behaviour, since the start shows it.
  # The module isn't found when the function that starts the server is itself named as data, like in
  # Task.start_link(:gen_server, :enter_loop, [:my_server, [], state]).
  #
  # The module of a special process is found the same way, where the process hands sys a system message,
  # like in :sys.handle_system_msg(msg, from, parent, __MODULE__, debug, state).
  #
  # One that a running server switches to is found too, in a tuple that a callback returns, like
  # {:change_callback_module, :my_server} (see Hologram.Compiler.OtpBehaviours.switch_tuples/0). The
  # tuple counts wherever it's written, since a helper can build it, and its tag and size are specific
  # enough to tell it apart from other data. A module held in a variable isn't found there either.
  #
  # The start functions of the child specs are read as calls too, also when they aren't written out,
  # since a child spec passes args to its start function like a call does (see list_start_calls/1). A
  # start function can run the function its args name, like :proc_lib.start_link/3 or :erlang.apply/3,
  # and that one can run another in turn, so what a start function runs is followed to any depth.
  #
  # A variable isn't followed to its value. The start tuple that gets to the supervisor is nearly always
  # written out somewhere, so it's taken for a start function wherever it's written, not only in a child
  # spec, and so are a module, a function and an args list next to each other in a call, which can be one
  # of a helper that builds the child spec. There the function's name has to start with "start", like
  # start_link, since a lot of other data looks the same, such as {MyApp.Billing, :charge, [user]} or the
  # reason {GenServer, :call, [server, request]}, and the function it names can be server code that must
  # not get to the browser. In the place of a start tuple in a child spec, any name counts. What has such
  # a name and still isn't a start function is taken for one, like a tuple that a call runs with args of
  # its own in front, when that call is itself named as data or gets the tuple in a variable. That costs
  # only size: the functions of that name that take the written args and more.
  #
  # A supervisor can add args to the ones in a child spec: a DynamicSupervisor puts its :extra_arguments
  # in front of them, and a :simple_one_for_one supervisor puts the ones start_child/2 gets after them.
  # The code doesn't show which supervisor gets a child spec, so a start function is taken for one of
  # every arity it can be called with, up to @max_start_arity (see start_arities/3). The functions that
  # run only on the server, like a page's init/3, are taken only with the args the code shows, since
  # their code must not get to the browser because of a guess. So is a function that a start function
  # runs, since the added args go to the start function. A guessed arity can still reach a function like
  # Hologram.DB.sql/3 through the code it calls. Then the build fails, also when no supervisor calls the
  # start function with that arity (see Hologram.Compiler.validate_server_only_mfas!/1).
  #
  # Some starts aren't found:
  #
  #   * one whose module or function is held in a variable, or whose function has a name that doesn't
  #     start with "start", unless it's in the place of a start tuple in a child spec
  #   * what a start function runs, when its whole args list, or the one of the function it runs, is held
  #     in a variable, or when the supervisor adds some of the args that name it
  #   * the module of a server, when it's held in a variable, like in GenServer.start_link(mod, arg). An
  #     Elixir module that declares its OTP behaviour still gets its callbacks where the code names it.
  #     An Erlang module, or an Elixir one that declares none, doesn't
  #   * the module of a server, when the args list that names it is held in a variable, like in
  #     args = [:my_server, [], []], or has its tail in one, like in [:my_server | rest]. The function
  #     that starts it is found
  #   * one built by a helper in another module that gets the module alone, like Specs.child(MyServer),
  #     where the module isn't found as a child either, or gets args that aren't a written list or are a
  #     keyword list, like Specs.child(MyServer, :start_link, args)
  #   * one built by a helper that gets its parts as options, like
  #     child(mod: MyServer, fun: :start_link, args: [x])
  #
  # Nor are children that a match takes out of a tuple, like in {a, b} = {A, B}.
  #
  # Hologram.Compiler.LibraryIR keeps the bodies of only the functions whose code can hold what is found
  # here, so finding something new may need a change there.

  import Hologram.Compiler.MFARunners, only: [is_mfa_runner: 3]

  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.IR
  alias Hologram.Compiler.MFARunners
  alias Hologram.Compiler.OtpBehaviours
  alias Hologram.Reflection

  # The functions that take a child, or a module that OTP calls, as an argument of its own, each with
  # the index of that argument. The other functions of Elixir's supervisor modules take their children
  # in a list or in options, or take none.
  @child_functions %{
    {DynamicSupervisor, :start_child, 2} => 1,
    {DynamicSupervisor, :start_link, 2} => 0,
    {DynamicSupervisor, :start_link, 3} => 0,
    {Supervisor, :child_spec, 2} => 0,
    {Supervisor, :start_child, 2} => 1,
    {Supervisor, :start_link, 2} => 0,
    {Supervisor, :start_link, 3} => 0
  }

  # The highest arity of a function named start* in OTP.
  @max_start_arity 8

  @child_types [:supervisor, :worker]

  @restarts OtpBehaviours.restarts()

  @callback_module_functions OtpBehaviours.callback_module_functions()

  @switch_tuples OtpBehaviours.switch_tuples()

  # A call that a start function in the code makes: the one of the start function itself, or one that it
  # runs, or that a function it runs does. It's :unknown for one that can run any function.
  @type start_call ::
          {:run, MFARunners.named_call(IR.t())}
          | {:start, MFARunners.named_call(IR.t())}
          | :unknown

  @doc """
  Lists the call graph vertices of the children, of the modules that servers are started with, of the
  ones that running servers switch to and of the ones that special processes hand `:sys` in the given IR,
  each once, sorted.

  A child is the OTP vertex (see `Hologram.Compiler.CallGraph.otp_vertex/1`) of each Elixir module that
  is written in one of these places, and each start function:

    * an element of a list, or what a `for` gives for each element
    * the first element of a 2-tuple, except one written in the arguments of a call that runs the
      function it names, like `:rpc.pmap/3`
    * the value of a `:child_spec` key
    * the argument that takes a child in a call like `DynamicSupervisor.start_child/2`
    * an argument of a local call
    * the whole right side of a match
    * the whole result of a function, an anonymous function, a `with` or a `try`, or of a clause of a
      `case`, `cond`, `with`, `try`, `receive` or `for`, and so of a branch of an `if`

  A start function is taken from the place of a start tuple in a child spec: from a `:start` key in a
  map, a map update or a keyword list, and from the old 6-tuple form. With its module and its name
  written out, and a name that starts with `start`, like `start_link`, it's also taken from:

    * a `{module, function, args}` tuple anywhere, except one written in the arguments of a call that
      runs it, like `Registry.dispatch/3`
    * a module, a function and args next to each other in the arguments of a call, except a call that
      runs the function (see `Hologram.Compiler.MFARunners`) or that takes a module whose callbacks OTP
      calls (see `Hologram.Compiler.OtpBehaviours.callback_module_functions/0`). In a call that isn't a
      local one, the args have to be a written list that isn't a keyword list, unless it's empty, since
      otherwise they can be the options of the call.

  In these two, an Erlang module has to export the function with at least as many args as the code shows,
  since its name is a plain atom, like the ones in `{:error, :start_failed, [x]}`.

  A start function is listed with every arity it can be called with (see `start_arities/3`), since a
  supervisor can add args, like the `:extra_arguments` of a DynamicSupervisor, and the args list doesn't
  have to be written out. The arities of functions that run only on the server, like a page's `init/3`,
  are an exception: they're listed only for that many written args. A start function of an Erlang module
  is listed only with the arities the module exports, since a function it lacks would get a stub, but in
  the place of a start tuple in a child spec, also with the one of a written args list. An Elixir
  function that doesn't exist brings no code.

  When the start function is one that takes the module, the function and the args list to run, like
  `:proc_lib.start_link/3`, the function it names is listed too (see
  `Hologram.Compiler.MFARunners.run_calls/3`), when its args list is written out and only with the arity
  the code shows, and so on when that function is such a one itself.

  A module that a server is started with is the one that a function like `GenServer.start_link/3` takes,
  in a call or as a start function listed here (see
  `Hologram.Compiler.OtpBehaviours.callback_module_functions/0`), when it takes as many args as the code
  shows. It's listed as its server vertex (see `Hologram.Compiler.CallGraph.server_vertex/1`) when it's an
  Elixir module, and as its OTP vertex when it's an Erlang one. When none takes as many as a start
  function is written with, like in `{:gen_server, :start_link, [:my_server]}`, the server is taken from
  the written args of the one with the fewest args that has an atom in the server's place, since a
  supervisor can add the rest after them.

  The module that a special process gives `:sys.handle_system_msg/6,7` is listed as the same vertices.

  A module that a running server switches to is the one in a tuple like
  `{:change_callback_module, :my_server}` (see `Hologram.Compiler.OtpBehaviours.switch_tuples/0`),
  anywhere in the code, listed as the same vertices. Such a tuple is taken for the old 6-tuple form of a
  child spec only when it has a child's type, `:supervisor` or `:worker`, in the module's place.

  Patterns and guards are skipped, since they can't give a supervisor anything, and so is a tuple of
  two atoms under a `:label` key, which names the module a log report is about.
  """
  @spec list(IR.t()) :: [mfa]
  def list(ir) do
    ir
    |> collect([])
    |> Enum.flat_map(fn
      {:start, start, place} -> start_vertices(start, place)
      vertex -> [vertex]
    end)
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  Lists the calls that the start functions in the given IR make, in the order found, repeats kept: for
  each start function, the call of it, as `{:start, call}`, and when that one is written out and runs the
  function its args name, like `:proc_lib.start_link/3`, the calls its args name, as `{:run, call}` (see
  `Hologram.Compiler.MFARunners.run_calls/3`), each followed by the calls it runs in the same way, to
  any depth. What is taken for a start function is the same as in `list/1`.

  A start in a child spec that isn't written out, like one held in a variable, can run any function, so
  it's listed as `:unknown`, and a literal that isn't a start tuple isn't listed. A start function that
  runs the function its args name, or might be one, gives `:unknown` too when its module, its name or
  its args list isn't written out, after the call of the start function itself. So does such a function
  that a start function runs.

  A call holds the IR of its module, its function and its args list, none of which has to be written
  out, and the number of args that the function running it puts in front of the list. The args list is
  the one in the code: a supervisor can add args to the one of a start function (see `start_arities/3`),
  but not to the one of a function it runs.
  """
  @spec list_start_calls(IR.t()) :: [start_call]
  def list_start_calls(ir) do
    ir
    |> collect([])
    |> Enum.reverse()
    |> Enum.flat_map(fn
      {:start, start, _place} -> start_calls(start)
      _vertex -> []
    end)
  end

  @doc """
  Returns the arities of the given function that run only on the server: `init/3` and `command/3` of an
  Elixir module, or of one the code doesn't name, and the functions of
  `Hologram.Compiler.CallGraph.server_only_mfas/0`. The module and the function are IR, and there are none
  when the function isn't written out.
  """
  @spec server_only_arities(IR.t(), IR.t()) :: [arity]
  def server_only_arities(%IR.AtomType{value: module}, %IR.AtomType{value: function}) do
    if Reflection.alias?(module) do
      server_only_arities =
        for {^module, ^function, arity} <- CallGraph.server_only_mfas(), do: arity

      server_handler_arities(function) ++ server_only_arities
    else
      []
    end
  end

  def server_only_arities(_module, %IR.AtomType{value: function}),
    do: server_handler_arities(function)

  def server_only_arities(_module, _function), do: []

  @doc """
  Returns the arities that a start function with the given module, name and args list, which are IR, can
  be called with, in ascending order: from the number of args the code shows, which is 0 for a list that
  isn't written out, to the highest one that a start function has. When the code shows more args than
  that, it's the number of them alone.

  The arities of a function that runs only on the server (see `server_only_arities/2`) are left out,
  except the one of an args list that is written out, since its code must not get to the browser because
  a supervisor might add args.
  """
  @spec start_arities(IR.t(), IR.t(), IR.t()) :: [arity]
  def start_arities(module, function, args) do
    min_arity = min_arity(args)
    arities = Enum.to_list(min_arity..max(min_arity, @max_start_arity))
    server_only_arities = server_only_arities(module, function)

    case args do
      %IR.ListType{} -> [min_arity | tl(arities) -- server_only_arities]
      _not_written_out -> arities -- server_only_arities
    end
  end

  @doc """
  Whether the given function name is one that start functions have, like `start_link` or
  `start_monitor`.
  """
  @spec start_name?(atom) :: boolean
  def start_name?(function) do
    function
    |> Atom.to_string()
    |> String.starts_with?("start")
  end

  defp add_child(vertices, mfa, args) do
    case @child_functions do
      %{^mfa => index} -> add_module(vertices, Enum.at(args, index))
      _other_functions -> vertices
    end
  end

  defp add_module(vertices, %IR.AtomType{value: value}) do
    if Reflection.alias?(value), do: [CallGraph.otp_vertex(value) | vertices], else: vertices
  end

  defp add_module(vertices, _ir), do: vertices

  # Adds the start functions that three arguments next to each other name, for the args of a call.
  defp add_neighbours(vertices, args) do
    args
    |> Enum.chunk_every(3, 1, :discard)
    |> Enum.reduce(vertices, &add_start(&2, &1))
  end

  # The same for a call that isn't a local one, whose arguments can be anything, like a module, an atom
  # and options.
  defp add_neighbours_with_list(vertices, args) do
    args
    |> Enum.chunk_every(3, 1, :discard)
    |> Enum.filter(fn [_module, _function, start_args] -> plain_list?(start_args) end)
    |> Enum.reduce(vertices, &add_start(&2, &1))
  end

  # Adds the module that the given code gives as its result, when it's written there. The branches of a
  # case and the like are clauses, which add their own.
  defp add_result(vertices, %IR.Block{expressions: expressions}),
    do: add_result(vertices, List.last(expressions))

  defp add_result(vertices, ir), do: add_module(vertices, ir)

  defp add_server(vertices, %IR.AtomType{value: value}, _kind) do
    [CallGraph.started_vertex(value) | vertices]
  end

  defp add_server(vertices, %IR.TupleType{data: [module, _id]}, :handler),
    do: add_server(vertices, module, :module)

  defp add_server(vertices, %IR.TupleType{data: [handler, _args]}, :new_handler),
    do: add_server(vertices, handler, :handler)

  defp add_server(vertices, _ir, _kind), do: vertices

  defp add_servers(vertices, mfa, args) do
    case @callback_module_functions do
      %{^mfa => {index, kind}} -> add_server(vertices, Enum.at(args, index), kind)
      _other_functions -> vertices
    end
  end

  # Adds a start tuple of the given module, function and args when they name a start function.
  defp add_start(vertices, data) do
    if start?(data),
      do: [{:start, %IR.TupleType{data: data}, :anywhere} | vertices],
      else: vertices
  end

  # Whether the given function takes a callback module and an atom is written in its place.
  defp atom_server?(mfa, args) do
    case @callback_module_functions do
      %{^mfa => {index, _kind}} -> match?(%IR.AtomType{}, Enum.at(args, index))
      _other_functions -> false
    end
  end

  # Collects the vertices of the children, of the servers and of the modules that servers switch to, and a
  # {:start, ir, place} entry for each start function and for each value in the place of a start tuple,
  # whatever it is, the last found first. The place is :child_spec for the one of a start tuple in a child
  # spec, and :anywhere for any other.
  defp collect(%IR.AnonymousFunctionCall{function: function, args: args}, vertices),
    do: collect([function, args], add_neighbours_with_list(vertices, args))

  defp collect(%IR.Clause{body: body}, vertices), do: collect_result(body, vertices)

  defp collect(%IR.Comprehension{mapper: mapper} = ir, vertices),
    do: collect_fields(ir, add_result(vertices, mapper))

  defp collect(%IR.ComprehensionBitstringGenerator{body: body}, vertices),
    do: collect(body, vertices)

  defp collect(%IR.CondClause{body: body} = ir, vertices),
    do: collect_fields(ir, add_result(vertices, body))

  defp collect(%IR.ConsOperator{head: head, tail: tail}, vertices) do
    collect([head, tail], add_module(vertices, head))
  end

  defp collect(%IR.FunctionClause{body: body}, vertices), do: collect_result(body, vertices)

  defp collect(%IR.ListType{data: data}, vertices) do
    collect(data, Enum.reduce(data, vertices, &add_module(&2, &1)))
  end

  defp collect(%IR.LocalFunctionCall{args: args}, vertices) do
    vertices = Enum.reduce(args, vertices, &add_module(&2, &1))
    collect(args, add_neighbours(vertices, args))
  end

  defp collect(%IR.MapType{data: data}, vertices) do
    collect_options(data, vertices)
  end

  defp collect(%IR.MapUpdateOperator{map: map, data: data}, vertices) do
    collect(map, collect_options(data, vertices))
  end

  defp collect(%IR.MatchOperator{right: right}, vertices), do: collect_result(right, vertices)

  defp collect(
         %IR.RemoteFunctionCall{
           module: %IR.AtomType{value: module},
           function: function,
           args: args
         },
         vertices
       ) do
    mfa = {module, function, length(args)}

    vertices =
      vertices
      |> add_child(mfa, args)
      |> add_servers(mfa, args)

    if runs_or_takes_module?(mfa),
      do: collect(split_args(mfa, args), vertices),
      else: collect(args, add_neighbours_with_list(vertices, args))
  end

  defp collect(%IR.RemoteFunctionCall{module: module, args: args}, vertices),
    do: collect([module, args], add_neighbours_with_list(vertices, args))

  defp collect(%IR.Try{body: body} = ir, vertices),
    do: collect_fields(ir, add_result(vertices, body))

  defp collect(%IR.TryCatchClause{body: body}, vertices), do: collect_result(body, vertices)

  defp collect(%IR.TryRescueClause{body: body}, vertices), do: collect_result(body, vertices)

  # A child spec's 6-tuple can look like a :swap_handler tuple when the child's id is :swap_handler. The
  # child's type tells them apart, since it's where the other tuple has the handler's module. So a tuple
  # with a type written there is read as a child spec, and any other :swap_handler tuple as a switch.
  defp collect(
         %IR.TupleType{
           data:
             [
               _id,
               _start,
               %IR.AtomType{value: restart},
               _shutdown,
               %IR.AtomType{value: type},
               _modules
             ] = data
         },
         vertices
       )
       when restart in @restarts and type in @child_types,
       do: collect_child_spec(data, vertices)

  defp collect(%IR.TupleType{data: [%IR.AtomType{value: tag} | _rest] = data}, vertices)
       when is_map_key(@switch_tuples, {tag, length(data)}) do
    {index, kind} = @switch_tuples[{tag, length(data)}]
    collect(data, add_server(vertices, Enum.at(data, index), kind))
  end

  defp collect(%IR.TupleType{data: [first, second]}, vertices) do
    collect_option({first, second}, add_module(vertices, first))
  end

  defp collect(
         %IR.TupleType{
           data: [_id, _start, %IR.AtomType{value: restart}, _shutdown, _type, _modules] = data
         },
         vertices
       )
       when restart in @restarts,
       do: collect_child_spec(data, vertices)

  defp collect(%IR.TupleType{data: [_module, _function, _args] = data}, vertices),
    do: collect(data, add_start(vertices, data))

  defp collect(%IR.With{body: body} = ir, vertices),
    do: collect_fields(ir, add_result(vertices, body))

  defp collect(%IR.WithMatchClause{expression: expression}, vertices),
    do: collect_result(expression, vertices)

  defp collect(%_struct{} = ir, vertices), do: collect_fields(ir, vertices)

  defp collect(list, vertices) when is_list(list), do: Enum.reduce(list, vertices, &collect/2)

  # Not every map in the IR is a struct: the reducer of a comprehension is a plain map.
  defp collect(map, vertices) when is_map(map) do
    map
    |> Map.values()
    |> collect(vertices)
  end

  defp collect(tuple, vertices) when is_tuple(tuple) do
    tuple
    |> Tuple.to_list()
    |> collect(vertices)
  end

  defp collect(_ir, vertices), do: vertices

  defp collect_child_spec([id, start, _restart, shutdown, type, modules], vertices),
    do: collect([shutdown, type, modules], collect_start(start, collect(id, vertices)))

  defp collect_fields(ir, vertices) do
    ir
    |> Map.from_struct()
    |> collect(vertices)
  end

  # OTP's servers label their log reports with a tuple of a module and an atom, like
  # {Task.Supervisor, :terminating}, which looks like a child. Task.Supervised has that one, so taking
  # it for a child would bring the code of supervisors to each page that starts a task.
  defp collect_option(
         {%IR.AtomType{value: :label}, %IR.TupleType{data: [%IR.AtomType{}, %IR.AtomType{}]}},
         vertices
       ),
       do: vertices

  defp collect_option({%IR.AtomType{value: :child_spec}, value}, vertices),
    do: collect(value, add_module(vertices, value))

  defp collect_option({%IR.AtomType{value: :start}, value}, vertices),
    do: collect_start(value, vertices)

  defp collect_option({key, value}, vertices), do: collect([key, value], vertices)

  defp collect_options(pairs, vertices), do: Enum.reduce(pairs, vertices, &collect_option/2)

  defp collect_result(ir, vertices), do: collect(ir, add_result(vertices, ir))

  # The value is in the place of a start tuple. When it is one, only its elements are collected, so that
  # it isn't added again as a tuple that can be anywhere.
  defp collect_start(%IR.TupleType{data: [_module, _function, _args] = data} = start, vertices),
    do: collect(data, [{:start, start, :child_spec} | vertices])

  defp collect_start(start, vertices),
    do: collect(start, [{:start, start, :child_spec} | vertices])

  # The arities the given Erlang module exports the function with, none when there is no such module. An
  # incremental build keeps the answer it got when it last read the calling module: when the Erlang module
  # gains or loses the function later, the start counts, or stops counting, once the calling module's code
  # changes too.
  defp exported_arities(module, function) do
    if Code.ensure_loaded?(module) do
      for {^function, arity} <- module.module_info(:exports), do: arity
    else
      []
    end
  end

  # Whether the given Erlang module exports the function with as many args as the code shows, or more.
  defp exports_with_args?(module, function, args) do
    min_arity = min_arity(args)

    module
    |> exported_arities(function)
    |> Enum.any?(&(&1 >= min_arity))
  end

  # The given call and the calls it runs, to any depth. It ends, since a call that a call runs is written
  # in the args of that one.
  defp followed_calls(:unknown), do: [:unknown]

  defp followed_calls({module, function, args, front_args} = call) do
    run_calls =
      module
      |> MFARunners.run_calls(function, MFARunners.put_front_args(args, front_args))
      |> Enum.flat_map(&followed_calls/1)

    [{:run, call} | run_calls]
  end

  # The arities that a start function in the given place is listed with.
  defp listed_arities(module, function, args, place) do
    arities = start_arities(module, function, args)

    if Reflection.alias?(module.value) do
      arities
    else
      exported_arities =
        module.value
        |> exported_arities(function.value)
        |> Enum.filter(&(&1 in arities))

      if place == :child_spec and is_struct(args, IR.ListType),
        do: [hd(arities) | exported_arities],
        else: exported_arities
    end
  end

  # The number of args the code shows in an args list, which can have a tail that isn't written out.
  defp min_arity(%IR.ConsOperator{tail: tail}), do: 1 + min_arity(tail)
  defp min_arity(%IR.ListType{data: args}), do: length(args)
  defp min_arity(_not_written_out), do: 0

  defp named_parts({module, function, args, _front_args}), do: [module, function, args]

  defp option?(%IR.TupleType{data: [%IR.AtomType{}, _value]}), do: true
  defp option?(_ir), do: false

  # Whether the given IR is a written list, but not a keyword list, unless it's empty.
  defp plain_list?(%IR.ListType{data: []}), do: true
  defp plain_list?(%IR.ListType{data: data}), do: not Enum.all?(data, &option?/1)
  defp plain_list?(_ir), do: false

  # Whether a call of the given function runs the function its args name, which gives it an edge of its
  # own, or takes a callback module, which can have the init arg or other data next to it.
  defp runs_or_takes_module?({:erlang, :apply, 3}), do: true

  defp runs_or_takes_module?({module, function, arity} = mfa),
    do: is_mfa_runner(module, function, arity) or is_map_key(@callback_module_functions, mfa)

  defp server_handler_arities(function) do
    for {^function, arity} <- OtpBehaviours.server_handlers(), do: arity
  end

  # The arguments of a call, with the module, the function and the args of each function it runs next to
  # each other when the call takes them in a tuple, like Registry.dispatch/3 and :rpc.pmap/3. The call
  # can put args in front of the written ones, so such a tuple isn't a start tuple, and the module in it
  # isn't a child.
  defp split_args({module, function, _arity}, args) do
    case MFARunners.split_ir(module, function, args) do
      nil ->
        args

      {named_calls, other_args} ->
        Enum.flat_map(named_calls, &named_parts/1) ++ other_args
    end
  end

  # Whether the given module, function and args, written outside the place of a start tuple in a child
  # spec, name a start function.
  defp start?([%IR.AtomType{value: module}, %IR.AtomType{value: function}, args]) do
    start_args?(args) and start_name?(function) and
      (Reflection.alias?(module) or exports_with_args?(module, function, args))
  end

  defp start?(_not_written_out), do: false

  defp start_args?(%IR.ListType{}), do: true
  defp start_args?(args), do: not MFARunners.written_value?(args)

  defp start_calls(%IR.TupleType{data: [module, function, args]}) do
    [{:run, call} | run_calls] = followed_calls({module, function, args, 0})
    [{:start, call} | run_calls]
  end

  defp start_calls(start), do: unknown_calls(start)

  # The vertices of the functions a call that a start function makes can run.
  defp start_call_vertices(
         {:start, {%IR.AtomType{} = module, %IR.AtomType{} = function, args, 0}},
         place
       ) do
    if start_args?(args) do
      for arity <- listed_arities(module, function, args, place),
          do: {module.value, function.value, arity}
    else
      []
    end
  end

  defp start_call_vertices(
         {:run,
          {%IR.AtomType{value: module}, %IR.AtomType{value: function}, %IR.ListType{data: args},
           front_args}},
         _place
       ),
       do: [{module, function, front_args + length(args)}]

  defp start_call_vertices(_not_written_out, _place), do: []

  # The server that a start function starts, when it's written out. When no function with the written
  # arity starts one, the supervisor adds the missing args, which are taken to come after the written
  # ones, and the first higher arity with an atom in the server's place counts. With more args, another
  # one would be taken for the server, like :ok in {:gen_server, :start_link, [:my_server, :ok]}.
  defp start_servers(%IR.TupleType{
         data: [
           %IR.AtomType{value: module} = module_ir,
           %IR.AtomType{value: function} = function_ir,
           %IR.ListType{data: args} = args_ir
         ]
       }) do
    [written_arity | higher_arities] = start_arities(module_ir, function_ir, args_ir)

    server_arity =
      if is_map_key(@callback_module_functions, {module, function, written_arity}),
        do: written_arity,
        else: Enum.find(higher_arities, &atom_server?({module, function, &1}, args))

    add_servers([], {module, function, server_arity}, args)
  end

  defp start_servers(_not_written_out), do: []

  defp start_vertices(start, place) do
    mfas =
      start
      |> start_calls()
      |> Enum.flat_map(&start_call_vertices(&1, place))

    mfas ++ start_servers(start)
  end

  # What a start tuple or an args list that isn't written out can run, which is any function. A literal
  # in its place can't be one.
  defp unknown_calls(ir), do: if(MFARunners.written_value?(ir), do: [], else: [:unknown])
end
