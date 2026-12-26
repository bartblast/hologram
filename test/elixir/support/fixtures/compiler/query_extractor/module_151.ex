# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.QueryExtractor.Module151 do
  # Query builders comparing the functions they make.

  import Hologram.Commons.TestUtils, only: [wrap_term: 1]
  import Hologram.Query

  alias Hologram.Query.Stage
  alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module153

  def bound_fns_on_one_line(messages) do
    _functions = [first = fn _x -> 1 end, second = fn _x -> 1 end]

    count =
      [first, second]
      |> Enum.uniq()
      |> length()

    take(messages, ^count)
  end

  def captures_on_two_lines(messages) do
    first = &String.length/1
    second = &String.length/1

    count =
      [first, second]
      |> Enum.uniq()
      |> length()

    take(messages, ^count)
  end

  def computed_module(messages) do
    module = wrap_term(String)

    count =
      [&module.length/1, &String.length/1]
      |> Enum.uniq()
      |> length()

    take(messages, ^count)
  end

  def equal_values(messages) do
    first = wrap(1)
    second = wrap(1.0)
    count = if first == second, do: 1, else: 2

    take(messages, ^count)
  end

  def fn_made_inside_fn(messages) do
    outside = wrap(1)

    inside =
      [1]
      |> Enum.map(fn x -> wrap(x) end)
      |> hd()

    count =
      [outside, inside]
      |> Enum.uniq()
      |> length()

    take(messages, ^count)
  end

  def fn_on_two_lines(messages) do
    first = wrap(1)
    second = wrap(1)
    third = wrap(2)

    count =
      [first, second, third]
      |> Enum.uniq()
      |> length()

    take(messages, ^count)
  end

  def fns_in_fn(messages) do
    count =
      [1]
      |> Enum.map(fn _x -> length(Enum.uniq([fn _y -> 1 end, fn _y -> 1 end])) end)
      |> hd()

    take(messages, ^count)
  end

  def fns_in_two_clauses(messages) do
    count =
      [made_in_clause(:first), made_in_clause(:second)]
      |> Enum.uniq()
      |> length()

    take(messages, ^count)
  end

  def fns_on_one_line(messages) do
    count =
      [fn _x -> 1 end, fn _x -> 1 end]
      |> Enum.uniq()
      |> length()

    take(messages, ^count)
  end

  def local_captures(messages) do
    first = &wrap/1
    second = &wrap/1

    count =
      [first, second]
      |> Enum.uniq()
      |> length()

    take(messages, ^count)
  end

  def macro_captures(messages) do
    count =
      [&to_string/1, &to_string/1]
      |> Enum.uniq()
      |> length()

    take(messages, ^count)
  end

  def made_by_helper(messages) do
    count =
      [__MODULE__.string_length(), &String.length/1]
      |> Enum.uniq()
      |> length()

    take(messages, ^count)
  end

  def made_in_own_clause(messages, function) do
    count =
      [function, &String.length/1]
      |> Enum.uniq()
      |> length()

    take(messages, ^count)
  end

  def map_keys(messages) do
    first = wrap(1)
    second = wrap(1)
    count = map_size(%{first => 1, second => 2})

    take(messages, ^count)
  end

  def not_a_module(messages) do
    module = wrap_term("x")
    count = length([&module.not_a_module_fun/1])

    take(messages, ^count)
  end

  def read_module(messages) do
    count = length([&wrap_term/1])

    take(messages, ^count)
  end

  def refusal_in_capture(messages) do
    Module153.take_first(messages, [2], &only_one/1)
  end

  def refusal_in_fn(messages) do
    function = missing_reader()
    count = run_function(function, [%{missing: 1}, %{limit: 1}])

    take(messages, ^count)
  end

  def stage_captures(messages) do
    first = &Stage.count/1
    second = &Stage.count/1

    count =
      [first, second]
      |> Enum.uniq()
      |> length()

    take(messages, ^count)
  end

  def string_length, do: &String.length/1

  def undefined(messages) do
    module = wrap_term(String)
    count = length([&module.not_a_function/1])

    take(messages, ^count)
  end

  # Generated, so that both clauses' functions have the same text on the same line.
  for name <- [:first, :second] do
    defp made_in_clause(unquote(name)), do: fn _x -> 1 end
  end

  defp missing_reader do
    fn opts -> Map.new(opts).missing end
  end

  defp only_one(1), do: 1

  defp run_function(function, values) do
    values
    |> Enum.map(function)
    |> hd()
  end

  defp wrap(value), do: fn _x -> value end
end
