# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.ExJsConsistency.Elixir.FunctionClauseError.Module1 do
  def build_fun do
    fn
      1 -> :expr_1
      2 -> :expr_2
    end
  end

  def fix_unused_private_fun_warning, do: my_private_fun(2, 1)

  def my_fun(1, y), do: y

  def my_guarded_fun(x) when hd(x) === 1, do: :first

  def my_public_fun(x, 2), do: x + 2

  defp my_private_fun(2, y), do: y
end
