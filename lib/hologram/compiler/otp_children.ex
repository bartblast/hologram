defmodule Hologram.Compiler.OtpChildren do
  @moduledoc false

  # Finds what the code gives a supervisor to start: a supervisor gets its children as data, a module,
  # a {module, arg} tuple or a child spec, so the code that lists a child calls no function of it.
  # A module is taken for a child only where one can be written, because naming a module that has
  # child_spec/1, like Task, for another reason must not bring its child spec to the page. Data that
  # only looks like a child is taken for one too.

  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.IR
  alias Hologram.Reflection

  @restarts [:permanent, :temporary, :transient]

  # The modules whose functions take a child, or a module that OTP calls, as an argument.
  @supervisor_modules [DynamicSupervisor, PartitionSupervisor, Supervisor, Task.Supervisor]

  @doc """
  Lists the call graph vertices of the children in the given IR, each once, sorted.

  They are the OTP vertex (see `Hologram.Compiler.CallGraph.otp_vertex/1`) of each Elixir module that
  is an element of a list, the first element of a 2-tuple, the value of a `:child_spec` key or an
  argument of a function of Elixir's supervisor modules, and the start function of each child spec: of
  a `:start` key in a map, a map update or a keyword list, and of the old 6-tuple form.

  A start function whose args list isn't written out isn't listed, since its arity isn't known. The
  arity is the one of the args in the spec: args that the supervisor adds or changes, like with the
  `:extra_arguments` of a DynamicSupervisor, aren't counted.

  Patterns and guards are skipped, since they can't give a supervisor anything, and so is the value of
  a `:label` key, which names the module a log report is about.
  """
  @spec list(IR.t()) :: [mfa]
  def list(ir) do
    ir
    |> collect([])
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp add_module(vertices, %IR.AtomType{value: value}) do
    if Reflection.alias?(value), do: [CallGraph.otp_vertex(value) | vertices], else: vertices
  end

  defp add_module(vertices, _ir), do: vertices

  # The key and the value come from a map or a keyword list.
  defp add_option(vertices, %IR.AtomType{value: :child_spec}, value),
    do: add_module(vertices, value)

  defp add_option(vertices, %IR.AtomType{value: :start}, value),
    do: add_start_function(vertices, value)

  defp add_option(vertices, _key, _value), do: vertices

  defp add_start_function(vertices, %IR.TupleType{
         data: [
           %IR.AtomType{value: module},
           %IR.AtomType{value: function},
           %IR.ListType{data: args}
         ]
       }) do
    [{module, function, length(args)} | vertices]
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
         %IR.RemoteFunctionCall{module: %IR.AtomType{value: module}, args: args},
         vertices
       )
       when module in @supervisor_modules do
    collect(args, Enum.reduce(args, vertices, &add_module(&2, &1)))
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
  defp collect_option({%IR.AtomType{value: :label}, _value}, vertices), do: vertices

  defp collect_option({key, value}, vertices) do
    collect([key, value], add_option(vertices, key, value))
  end

  defp collect_options(pairs, vertices), do: Enum.reduce(pairs, vertices, &collect_option/2)
end
