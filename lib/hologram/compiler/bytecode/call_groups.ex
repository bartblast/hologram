defmodule Hologram.Compiler.Bytecode.CallGroups do
  @moduledoc false

  # Finds the functions of a module that call each other in a cycle through local calls, which can be
  # compiled into one JS function, with the calls between them as jumps.

  alias Hologram.Compiler.Bytecode.BeamFile

  # V8 doesn't optimize very big JS functions, so a bigger cycle stays separate functions.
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

  defp local_callee({:call, _arity, {module, name, arity}}, module), do: {name, arity}

  defp local_callee({:call_last, _arity, {module, name, arity}, _frame_size}, module),
    do: {name, arity}

  defp local_callee({:call_only, _arity, {module, name, arity}}, module), do: {name, arity}

  defp local_callee(_instruction, _module), do: nil

  defp total_size(members, sizes) do
    members
    |> Enum.map(&sizes[&1])
    |> Enum.sum()
  end
end
