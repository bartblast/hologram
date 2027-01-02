defmodule Hologram.Compiler.Bytecode.Atoms do
  @moduledoc false

  # Lists the atoms that the code of a compiled function has as values: the ones that are an operand of
  # an instruction and the ones in a literal. The names in a call aren't among them.

  alias Hologram.Compiler.Bytecode.BeamFile

  @doc """
  Returns the atoms that the given instructions have as an operand or in a literal. Each one is listed
  once.
  """
  @spec list([BeamFile.instruction()]) :: [atom]
  def list(instructions) do
    instructions
    |> collect_from_operand([])
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp collect_from_operand({:atom, atom}, acc), do: collect_from_term(atom, acc)

  defp collect_from_operand({:literal, term}, acc), do: collect_from_term(term, acc)

  defp collect_from_operand(operand, acc) when is_tuple(operand) do
    operand
    |> Tuple.to_list()
    |> collect_from_operand(acc)
  end

  defp collect_from_operand(operands, acc) when is_list(operands) do
    Enum.reduce(operands, acc, &collect_from_operand/2)
  end

  defp collect_from_operand(_operand, acc), do: acc

  # A literal can be an improper list.
  defp collect_from_term([head | tail], acc) do
    collect_from_term(tail, collect_from_term(head, acc))
  end

  defp collect_from_term(term, acc) when is_tuple(term) do
    term
    |> Tuple.to_list()
    |> collect_from_term(acc)
  end

  defp collect_from_term(term, acc) when is_map(term) do
    term
    |> Map.to_list()
    |> collect_from_term(acc)
  end

  defp collect_from_term(term, acc) when is_atom(term), do: [term | acc]

  defp collect_from_term(_term, acc), do: acc
end
