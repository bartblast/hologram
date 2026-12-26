defmodule Hologram.Compiler.OtpChildren do
  @moduledoc false

  # Finds what the code gives a supervisor to start: a supervisor gets its children as data, a module,
  # a {module, arg} tuple or a child spec, so the code that lists a child calls no function of it.
  # A module is taken for a child only where one can be written, because naming a module that has
  # child_spec/1, like Task, for another reason must not bring its child spec to the page. So in a call
  # of a supervisor's function, only the argument that takes a child counts, not the supervisor to stop
  # or the module of a function to run. Data that only looks like a child is taken for one too.
  #
  # A module written in Erlang that the code starts a server with is found here too. Its name is a plain
  # atom, which can mean anything, so it's taken for a module only where a server is started with it.
  # It isn't found when the function that starts the server is itself named as data, like in
  # Task.start_link(:gen_server, :enter_loop, [:my_server, [], state]).
  #
  # The start functions of the child specs are read as calls too, also when they aren't written out,
  # since a child spec passes args to its start function like a call does (see list_start_calls/1). A
  # start function can run the function its args name, like :proc_lib.start_link/3 or :erlang.apply/3,
  # and that one can run another in turn, so what a start function runs is followed to any depth.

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

  @restarts OtpBehaviours.restarts()

  @start_functions OtpBehaviours.start_functions()

  @doc """
  Lists the call graph vertices of the children and of the servers written in Erlang in the given IR,
  each once, sorted.

  A child is the OTP vertex (see `Hologram.Compiler.CallGraph.otp_vertex/1`) of each Elixir module that
  is an element of a list, the first element of a 2-tuple, the value of a `:child_spec` key or the
  argument that takes a child in a call like `DynamicSupervisor.start_child/2`, and the start function
  of each child spec: of a `:start` key in a map, a map update or a keyword list, and of the old
  6-tuple form.

  A start function whose args list isn't written out isn't listed, since its arity isn't known. The
  arity is the one of the args in the spec: args that the supervisor adds or changes, like with the
  `:extra_arguments` of a DynamicSupervisor, aren't counted. When the start function is one that takes
  the module, the function and the args list to run, like `:proc_lib.start_link/3`, the function it
  names is listed too (see `Hologram.Compiler.MFARunners.run_calls/3`), and so on when that function is
  such a one itself.

  A server written in Erlang is the OTP vertex of the Erlang module that a function like
  `GenServer.start_link/3` takes, in a call or as the start function of a child spec (see
  `Hologram.Compiler.OtpBehaviours.start_functions/0`). An Elixir module in such a call isn't listed,
  since the module's own vertex leads to its OTP vertex.

  Patterns and guards are skipped, since they can't give a supervisor anything, and so is a tuple of
  two atoms under a `:label` key, which names the module a log report is about.
  """
  @spec list(IR.t()) :: [mfa]
  def list(ir) do
    ir
    |> collect([])
    |> Enum.flat_map(fn
      {:start, start} -> start_vertices(start)
      vertex -> [vertex]
    end)
    |> Enum.uniq()
    |> Enum.sort()
  end

  @doc """
  Lists the calls that the child specs in the given IR make, in the order found, repeats kept: for
  each `{module, function, args}` start tuple, the call of the start function, and when that one is
  written out and runs the function its args name, like `:proc_lib.start_link/3`, the calls its args
  name (see `Hologram.Compiler.MFARunners.run_calls/3`), each followed by the calls it runs in the same
  way, to any depth. A start tuple is taken from the same places as in `list/1`.

  A start that isn't written out, like one held in a variable, can run any function, so it's listed as
  `:unknown`, and a literal that isn't a start tuple isn't listed. A start function that runs the
  function its args name, or might be one, gives `:unknown` too when its module, its name or its args
  list isn't written out, after the call of the start function itself. So does such a function that a
  start function runs.

  A call holds the IR of its module, its function and its args list, none of which has to be written
  out, and the number of args that the function running it puts in front of the list.
  """
  @spec list_start_calls(IR.t()) :: [MFARunners.named_call(IR.t()) | :unknown]
  def list_start_calls(ir) do
    ir
    |> collect([])
    |> Enum.reverse()
    |> Enum.flat_map(fn
      {:start, start} -> start_calls(start)
      _vertex -> []
    end)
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

  # The key and the value come from a map or a keyword list.
  defp add_option(vertices, %IR.AtomType{value: :child_spec}, value),
    do: add_module(vertices, value)

  defp add_option(vertices, %IR.AtomType{value: :start}, value),
    do: [{:start, value} | vertices]

  defp add_option(vertices, _key, _value), do: vertices

  defp add_server(vertices, %IR.AtomType{value: value}, _kind) do
    if Reflection.alias?(value), do: vertices, else: [CallGraph.otp_vertex(value) | vertices]
  end

  defp add_server(vertices, %IR.TupleType{data: [module, _id]}, :handler),
    do: add_server(vertices, module, :module)

  defp add_server(vertices, %IR.TupleType{data: [handler, _args]}, :new_handler),
    do: add_server(vertices, handler, :handler)

  defp add_server(vertices, _ir, _kind), do: vertices

  defp add_servers(vertices, mfa, args) do
    case @start_functions do
      %{^mfa => {index, kind}} -> add_server(vertices, Enum.at(args, index), kind)
      _other_functions -> vertices
    end
  end

  # Collects the vertices of the children and of the servers, and a {:start, ir} entry for each value in
  # the place of a start tuple, whatever it is, the last found first.
  defp collect(%IR.Clause{body: body}, vertices), do: collect(body, vertices)

  defp collect(%IR.ComprehensionBitstringGenerator{body: body}, vertices),
    do: collect(body, vertices)

  defp collect(%IR.ConsOperator{head: head, tail: tail}, vertices) do
    collect([head, tail], add_module(vertices, head))
  end

  defp collect(%IR.FunctionClause{body: body}, vertices), do: collect(body, vertices)

  defp collect(%IR.ListType{data: data}, vertices) do
    collect(data, Enum.reduce(data, vertices, &add_module(&2, &1)))
  end

  defp collect(%IR.MapType{data: data}, vertices) do
    collect_options(data, vertices)
  end

  defp collect(%IR.MapUpdateOperator{map: map, data: data}, vertices) do
    collect(map, collect_options(data, vertices))
  end

  defp collect(%IR.MatchOperator{right: right}, vertices), do: collect(right, vertices)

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

    collect(args, vertices)
  end

  defp collect(%IR.TryCatchClause{body: body}, vertices), do: collect(body, vertices)

  defp collect(%IR.TupleType{data: [first, second]}, vertices) do
    collect_option({first, second}, add_module(vertices, first))
  end

  defp collect(
         %IR.TupleType{
           data: [_id, start, %IR.AtomType{value: restart}, _shutdown, _type, _modules] = data
         },
         vertices
       )
       when restart in @restarts do
    collect(data, [{:start, start} | vertices])
  end

  defp collect(%IR.WithMatchClause{expression: expression}, vertices),
    do: collect(expression, vertices)

  defp collect(%_struct{} = ir, vertices) do
    ir
    |> Map.from_struct()
    |> collect(vertices)
  end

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

  # OTP's servers label their log reports with a tuple of a module and an atom, like
  # {Task.Supervisor, :terminating}, which looks like a child. Task.Supervised has that one, so taking
  # it for a child would bring the code of supervisors to each page that starts a task.
  defp collect_option(
         {%IR.AtomType{value: :label}, %IR.TupleType{data: [%IR.AtomType{}, %IR.AtomType{}]}},
         vertices
       ),
       do: vertices

  defp collect_option({key, value}, vertices) do
    collect([key, value], add_option(vertices, key, value))
  end

  defp collect_options(pairs, vertices), do: Enum.reduce(pairs, vertices, &collect_option/2)

  # The given call and the calls it runs, to any depth. It ends, since a call that a call runs is written
  # in the args of that one.
  defp followed_calls(:unknown), do: [:unknown]

  defp followed_calls({module, function, args, front_args} = call) do
    run_calls =
      module
      |> MFARunners.run_calls(function, MFARunners.put_front_args(args, front_args))
      |> Enum.flat_map(&followed_calls/1)

    [call | run_calls]
  end

  defp start_calls(%IR.TupleType{data: [module, function, args]}),
    do: followed_calls({module, function, args, 0})

  defp start_calls(start), do: unknown_calls(start)

  # The server that a start function starts, when it's written out.
  defp start_servers(%IR.TupleType{
         data: [
           %IR.AtomType{value: module},
           %IR.AtomType{value: function},
           %IR.ListType{data: args}
         ]
       }),
       do: add_servers([], {module, function, length(args)}, args)

  defp start_servers(_not_written_out), do: []

  defp start_vertices(start) do
    mfas =
      for {%IR.AtomType{value: module}, %IR.AtomType{value: function}, %IR.ListType{data: args},
           front_args} <- start_calls(start) do
        {module, function, front_args + length(args)}
      end

    mfas ++ start_servers(start)
  end

  # What a start tuple or an args list that isn't written out can run, which is any function. A literal
  # in its place can't be one.
  defp unknown_calls(ir), do: if(MFARunners.written_value?(ir), do: [], else: [:unknown])
end
