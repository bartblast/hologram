defmodule Hologram.Compiler.Bytecode.SmallIntegers do
  @moduledoc false

  # The JS of instructions that compute small integers in place. An integer term is a JS number
  # when it's in the safe range and a BigInt beyond it, and every other term is an object, so a
  # typeof check tells a small integer from everything else.

  alias Hologram.Compiler.Bytecode.Context

  # Number.MAX_SAFE_INTEGER, the largest integer a JavaScript Number holds exactly.
  @max_safe_integer 9_007_199_254_740_991

  defguardp is_small(value) when abs(value) <= @max_safe_integer

  @doc """
  Returns the JS literal of an integer term, in the form `Type.integer` gives it on the client: a
  number inside the safe range, a BigInt beyond it.
  """
  @spec literal(integer) :: String.t()
  def literal(value) when is_small(value), do: Integer.to_string(value)

  def literal(value), do: "#{value}n"

  @doc """
  Returns the JS of two operands that can be computed in place, and the JS check that both are
  small integers at run time.

  Each operand has to be an x or y register or an integer literal in the safe range, with at least
  one register. Returns `:error` otherwise. An fr register doesn't count, as it holds a raw JS
  number that isn't a term.
  """
  @spec operands(Context.t(), [term]) ::
          {:ok, [String.t()], String.t(), Context.t()} | :error
  def operands(context, [_left, _right] = operands) do
    plain_operands = Enum.map(operands, &untyped/1)
    registers = Enum.filter(plain_operands, &register?/1)

    if registers != [] and Enum.all?(plain_operands, &(register?(&1) or small_literal?(&1))) do
      {operands_js, new_context} = Enum.map_reduce(plain_operands, context, &operand(&2, &1))

      check_js =
        registers
        |> Enum.uniq()
        |> Enum.map_join(" && ", fn {kind, n} -> ~s/typeof #{kind}#{n} === "number"/ end)

      {:ok, operands_js, check_js, new_context}
    else
      :error
    end
  end

  defp operand(context, {:integer, value}), do: {literal(value), context}

  defp operand(context, register), do: Context.register(context, register)

  defp register?({kind, _n}), do: kind in [:x, :y]

  defp register?(_operand), do: false

  defp small_literal?({:integer, value}), do: is_small(value)

  defp small_literal?(_operand), do: false

  defp untyped({:tr, register, _type}), do: register

  defp untyped(operand), do: operand
end
