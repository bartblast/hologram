# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module2 do
  def field_in_guard(x) when x.my_field === 1, do: :first

  def field_in_guard(_x), do: :second

  def my_field, do: 1

  def non_boolean_left_side_of_and(x) when x and is_atom(x), do: :first

  def non_boolean_left_side_of_and(_x), do: :second

  def non_boolean_left_side_of_or(x) when x or is_atom(x), do: :first

  def non_boolean_left_side_of_or(_x), do: :second

  def raising_guard(x) when hd(x) === 1, do: :first

  def raising_guard(_x), do: :second

  def raising_guard_with_next_guard(x) when hd(x) === 1 when is_list(x), do: :first

  def raising_guard_with_next_guard(_x), do: :second

  def raising_guard_without_next_clause(x) when hd(x) === 1, do: :first

  def raising_left_side_of_or(x) when hd(x) === 1 or is_list(x), do: :first

  def raising_left_side_of_or(_x), do: :second
end
