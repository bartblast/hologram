defmodule Hologram.Compiler.Bytecode.KernelSupervisor do
  @moduledoc false

  # Tells whether a compiled function names OTP's kernel_sup. The client starts that process the
  # first time something asks for its name (see lib/hologram/kernel_supervisor.ex), so code that names
  # it needs the function that starts it, which no code calls.

  alias Hologram.Compiler.Bytecode.BeamFile

  @starter {:hologram_kernel, :start, 1}

  @doc """
  Whether one of the given instructions has the atom kernel_sup as an operand, or in a literal.
  """
  @spec named?([BeamFile.instruction()]) :: boolean
  def named?(instructions), do: in_operand?(instructions)

  @doc """
  Returns the function that starts kernel_sup on the client.
  """
  @spec starter() :: mfa
  def starter, do: @starter

  defp in_operand?({:atom, atom}), do: atom == :kernel_sup

  defp in_operand?({:literal, term}), do: in_term?(term)

  defp in_operand?(operand) when is_tuple(operand) do
    operand
    |> Tuple.to_list()
    |> in_operand?()
  end

  defp in_operand?(operands) when is_list(operands), do: Enum.any?(operands, &in_operand?/1)

  defp in_operand?(_operand), do: false

  # A literal can be an improper list.
  defp in_term?([head | tail]), do: in_term?(head) or in_term?(tail)

  defp in_term?(term) when is_tuple(term) do
    term
    |> Tuple.to_list()
    |> in_term?()
  end

  defp in_term?(term) when is_map(term) do
    term
    |> Map.to_list()
    |> in_term?()
  end

  defp in_term?(term), do: term == :kernel_sup
end
