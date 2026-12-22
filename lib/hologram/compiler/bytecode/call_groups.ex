defmodule Hologram.Compiler.Bytecode.CallGroups do
  @moduledoc false

  # Finds the functions of a module that call each other in a cycle through local calls, which can be
  # compiled into one JS function, with the calls between them as jumps, and numbers the labels of
  # such functions for that JS function.

  alias Hologram.Compiler.Bytecode.BeamFile

  # A cycle with more instructions than this stays separate functions. V8's optimizing compiler skips
  # a function with more than about 60 KB of bytecode, and a cycle merged into a function that big ran
  # slower than its separate functions. In a measurement, a merged cycle of about 1,500 instructions
  # was still under that and one of about 1,950 was over. The limit is lower, to leave room for
  # instructions that compile to a lot of JS.
  @max_instructions 500

  @doc """
  Returns the groups among the given functions of the given module: the sets of two or more functions
  that can all reach each other through local calls, with at most #{@max_instructions} BEAM
  instructions in their bodies together.

  The functions are in BEAM order, and only calls between them count. The members of a group are in
  BEAM order, and the groups are ordered by their first member.
  """
  @spec list([BeamFile.function_info()], module) :: [[{atom, arity}]]
  def list(functions, module) do
    sizes = Map.new(functions, &{{&1.name, &1.arity}, length(&1.body)})

    positions =
      functions
      |> Enum.with_index()
      |> Map.new(fn {function, index} -> {{function.name, function.arity}, index} end)

    functions
    |> cycles(module)
    |> Enum.filter(&(total_size(&1, sizes) <= @max_instructions))
    |> Enum.map(fn members -> Enum.sort_by(members, &positions[&1]) end)
    |> Enum.sort_by(fn [first | _rest] -> positions[first] end)
  end

  @doc """
  Returns the given members of a group with their labels numbered from 1 without gaps, in the order
  of the old numbers.

  The members can be far apart in their module, and so are their labels then. V8 runs a switch with
  such cases as a chain of comparisons, which is much slower than the jump table it makes for
  cases close together.
  """
  @spec number_labels([BeamFile.function_info()]) :: [BeamFile.function_info()]
  def number_labels(members) do
    numbers =
      members
      |> Enum.flat_map(&labels/1)
      |> Enum.uniq()
      |> Enum.sort()
      |> Enum.with_index(1)
      |> Map.new()

    Enum.map(members, fn member ->
      %{
        member
        | entry: Map.fetch!(numbers, member.entry),
          fail: Map.fetch!(numbers, member.fail),
          body: Enum.map(member.body, &number_instruction(&1, numbers))
      }
    end)
  end

  defp add_calls(graph, function, module) do
    for instruction <- function.body,
        callee = local_callee(instruction, module),
        :digraph.vertex(graph, callee) do
      :digraph.add_edge(graph, {function.name, function.arity}, callee)
    end
  end

  defp cycles(functions, module) do
    graph = :digraph.new()

    try do
      Enum.each(functions, &:digraph.add_vertex(graph, {&1.name, &1.arity}))
      Enum.each(functions, &add_calls(graph, &1, module))

      graph
      |> :digraph_utils.strong_components()
      |> Enum.filter(&match?([_first, _second | _rest], &1))
    after
      :digraph.delete(graph)
    end
  end

  defp labels(function) do
    body_labels = for {:label, label} <- function.body, do: label

    [function.fail, function.entry | body_labels]
  end

  defp local_callee({:call, _arity, {module, name, arity}}, module), do: {name, arity}

  defp local_callee({:call_last, _arity, {module, name, arity}, _frame_size}, module),
    do: {name, arity}

  defp local_callee({:call_only, _arity, {module, name, arity}}, module), do: {name, arity}

  defp local_callee(_instruction, _module), do: nil

  defp number_instruction({:label, label}, numbers), do: {:label, Map.fetch!(numbers, label)}

  # The label of a call_fun2 is the entry of the lambda it calls, which can be outside the group. No
  # code jumps to it.
  defp number_instruction({:call_fun2, _tag, _arity, _fun} = instruction, _numbers),
    do: instruction

  defp number_instruction(instruction, numbers) when is_tuple(instruction) do
    instruction
    |> Tuple.to_list()
    |> Enum.map(&number_operand(&1, numbers))
    |> List.to_tuple()
  end

  defp number_instruction(opcode, _numbers), do: opcode

  # {:f, 0} is no label. Any other label is one of the members', since BEAM code jumps only inside
  # its function.
  defp number_operand({:f, 0} = operand, _numbers), do: operand

  defp number_operand({:f, label}, numbers), do: {:f, Map.fetch!(numbers, label)}

  defp number_operand({:list, operands}, numbers),
    do: {:list, Enum.map(operands, &number_operand(&1, numbers))}

  defp number_operand(operand, _numbers), do: operand

  defp total_size(members, sizes) do
    members
    |> Enum.map(&sizes[&1])
    |> Enum.sum()
  end
end
