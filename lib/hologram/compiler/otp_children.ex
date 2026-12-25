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
  names is listed too (see `Hologram.Compiler.MFARunners`).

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
    |> Enum.uniq()
    |> Enum.sort()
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

  defp add_named_call(
         {%IR.AtomType{value: module}, %IR.AtomType{value: function}, %IR.ListType{data: args},
          front_args},
         vertices
       ),
       do: [{module, function, front_args + length(args)} | vertices]

  defp add_named_call(_not_written_out, vertices), do: vertices

  # The functions that a start function of a child spec runs, when its args name them.
  defp add_named_functions(vertices, {module, function, _arity}, args) do
    case MFARunners.split_ir(module, function, args) do
      nil -> vertices
      {named_calls, _other_args} -> Enum.reduce(named_calls, vertices, &add_named_call/2)
    end
  end

  # The key and the value come from a map or a keyword list.
  defp add_option(vertices, %IR.AtomType{value: :child_spec}, value),
    do: add_module(vertices, value)

  defp add_option(vertices, %IR.AtomType{value: :start}, value),
    do: add_start_function(vertices, value)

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

  defp add_start_function(vertices, %IR.TupleType{
         data: [
           %IR.AtomType{value: module},
           %IR.AtomType{value: function},
           %IR.ListType{data: args}
         ]
       }) do
    mfa = {module, function, length(args)}

    [mfa | vertices]
    |> add_named_functions(mfa, args)
    |> add_servers(mfa, args)
  end

  defp add_start_function(vertices, _ir), do: vertices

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
    collect(data, add_start_function(vertices, start))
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
end
