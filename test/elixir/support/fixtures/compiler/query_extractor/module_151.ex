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

  def compared_functions(messages) do
    first = wrap(1)
    second = wrap(2)
    count = if first < second, do: 1, else: 2

    take(messages, ^count)
  end

  def compared_keywords(messages) do
    equal? = Keyword.equal?(__MODULE__.default_options(), default_options())
    count = if equal?, do: 1, else: 2

    take(messages, ^count)
  end

  def compared_maps(messages) do
    first = %{wrap(1) => 1}
    second = %{wrap(2) => 1}
    count = if first < second, do: 1, else: 2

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

  def concatenated_keywords(messages) do
    options = [limit: 3] ++ __MODULE__.default_options() ++ default_options()

    count =
      [Keyword.get(options, :limit)]
      |> Enum.map(Keyword.get(options, :multiply))
      |> Enum.map(options[:add])
      |> hd()

    take(messages, ^count)
  end

  def default_options, do: [add: &add_one/1, limit: 5, multiply: fn value -> value * 10 end]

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

  def function_set(messages) do
    count =
      [wrap(1), wrap(2)]
      |> MapSet.new()
      |> MapSet.size()

    take(messages, ^count)
  end

  def functions_in_guard(messages) do
    count = lesser_count(wrap(1), wrap(2))

    take(messages, ^count)
  end

  def functions_in_guard_after_true_one(messages) do
    count = function_or_lesser_count(wrap(1), wrap(2))

    take(messages, ^count)
  end

  def functions_in_guard_before_false_one(messages) do
    count = lesser_or_atom_count(wrap(1), wrap(2))

    take(messages, ^count)
  end

  def functions_in_guard_before_true_one(messages) do
    count = lesser_or_function_count(wrap(1), wrap(2))

    take(messages, ^count)
  end

  def functions_in_keywords(messages) do
    count =
      [first: wrap(1), second: wrap(2)]
      |> Keyword.keys()
      |> length()

    take(messages, ^count)
  end

  def functions_tied_below_greatest(messages) do
    count =
      [{1, wrap(1)}, {1, wrap(2)}, {2, wrap(3)}]
      |> Enum.max()
      |> elem(0)

    take(messages, ^count)
  end

  def greater_function(messages) do
    count = length([max(wrap(1), wrap(2))])

    take(messages, ^count)
  end

  def greatest_function(messages) do
    count = length([Enum.max([wrap(1), wrap(2)])])

    take(messages, ^count)
  end

  def keyed_by_functions(messages) do
    count =
      %{wrap(1) => 1, wrap(2) => 2}
      |> Map.values()
      |> hd()

    take(messages, ^count)
  end

  def last_map_keyed_by_functions(messages) do
    count =
      [%{wrap(1) => 1, wrap(2) => 2}]
      |> List.last()
      |> map_size()

    take(messages, ^count)
  end

  def least_and_greatest_function(messages) do
    count =
      [wrap(1), wrap(2)]
      |> Enum.min_max()
      |> tuple_size()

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

  def map_in_guard(messages) do
    count = key_count(%{wrap(1) => 1, wrap(2) => 2})

    take(messages, ^count)
  end

  def map_keys(messages) do
    first = wrap(1)
    second = wrap(1)
    count = map_size(%{first => 1, second => 2})

    take(messages, ^count)
  end

  def merged_keywords(messages) do
    given_options = Keyword.put(default_options(), :limit, 3)
    options = Keyword.merge(__MODULE__.default_options(), given_options)

    take(messages, ^computed_count(options))
  end

  def merged_maps(messages) do
    defaults = Map.new(__MODULE__.default_options())

    given_options =
      default_options()
      |> Map.new()
      |> Map.put(:limit, 3)

    options = Map.merge(defaults, given_options)

    take(messages, ^computed_count(options))
  end

  def merged_maps_keyed_by_functions(messages) do
    merged = Map.merge(%{__MODULE__.wrap(1) => 1}, %{wrap(1) => 2})
    count = map_size(merged)

    take(messages, ^count)
  end

  def nested_map_in_keywords(messages) do
    options = [limit: 3, handlers: %{wrap(1) => 1, wrap(2) => 2}]
    count = Keyword.get(options, :limit)

    take(messages, ^count)
  end

  def not_a_module(messages) do
    module = wrap_term("x")
    count = length([&module.not_a_module_fun/1])

    take(messages, ^count)
  end

  def of_arity(1), do: fn _x -> 1 end

  def of_arity(2), do: fn _x, _y -> 1 end

  def option_with_default(messages) do
    options = Map.new(default_options())
    add = :maps.get(:add, options, __MODULE__.default_options()[:add])

    count =
      [1]
      |> Enum.map(add)
      |> hd()

    take(messages, ^count)
  end

  def other_arity_by_real_code(messages) do
    count =
      [__MODULE__.of_arity(1), of_arity(2)]
      |> Enum.uniq()
      |> length()

    take(messages, ^count)
  end

  def other_fn_by_real_code(messages) do
    count =
      [__MODULE__.wrap_twice(1), wrap(1)]
      |> Enum.uniq()
      |> length()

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

  def refusal_in_fn_part_without_line(messages) do
    function = value_lister()
    count = run_function(function, [1, 2])

    take(messages, ^count)
  end

  def same_capture_by_real_code(messages) do
    count =
      [__MODULE__.wrap_capture(), &wrap/1]
      |> Enum.uniq()
      |> length()

    take(messages, ^count)
  end

  def same_fn_by_real_code(messages) do
    count =
      [__MODULE__.wrap(1), wrap(1)]
      |> Enum.uniq()
      |> length()

    take(messages, ^count)
  end

  def same_fn_in_guard(messages) do
    count = equal_count(__MODULE__.wrap(1), wrap(1))

    take(messages, ^count)
  end

  def same_fn_in_head(messages) do
    count = same_count(__MODULE__.wrap(1), wrap(1))

    take(messages, ^count)
  end

  def same_fn_in_keys(messages) do
    count = map_size(%{__MODULE__.wrap(1) => 1, wrap(1) => 2})

    take(messages, ^count)
  end

  def same_stage_capture_by_real_code(messages) do
    count =
      [__MODULE__.stage_capture(), &Stage.count/1]
      |> Enum.uniq()
      |> length()

    take(messages, ^count)
  end

  def size_of_list_of_maps_keyed_by_functions(messages) do
    count = Enum.count([%{wrap(1) => 1, wrap(2) => 2}])

    take(messages, ^count)
  end

  def size_of_map_keyed_by_functions(messages) do
    count = map_size(%{wrap(1) => 1, wrap(2) => 2})

    take(messages, ^count)
  end

  def sorted_by_erlang(messages) do
    count = length(:lists.usort([wrap(1), wrap(2)]))

    take(messages, ^count)
  end

  def sorted_by_functions(messages) do
    count =
      [1, 2]
      |> Enum.sort_by(fn value -> value end, fn left, right -> left >= right end)
      |> hd()

    take(messages, ^count)
  end

  def sorted_capture_and_fn(messages) do
    last =
      [&String.length/1, wrap(1)]
      |> Enum.sort()
      |> List.last()

    count = if last == (&String.length/1), do: 1, else: 2

    take(messages, ^count)
  end

  def sorted_descending(messages) do
    count =
      [wrap(1), wrap(2)]
      |> Enum.sort(:desc)
      |> length()

    take(messages, ^count)
  end

  def sorted_equal_functions(messages) do
    count =
      [wrap(1), wrap(1)]
      |> Enum.sort()
      |> length()

    take(messages, ^count)
  end

  def sorted_functions(messages) do
    count =
      [wrap(1), wrap(2)]
      |> Enum.sort()
      |> length()

    take(messages, ^count)
  end

  def sorted_stage_capture(messages) do
    count =
      [&Stage.count/1, &String.length/1]
      |> Enum.sort()
      |> length()

    take(messages, ^count)
  end

  def sorted_tuples(messages) do
    count =
      [{2, wrap(1)}, {1, wrap(2)}]
      |> Enum.sort()
      |> hd()
      |> elem(0)

    take(messages, ^count)
  end

  def stage_capture, do: &Stage.count/1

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

  def wrap(value), do: fn _x -> value end

  def wrap_capture, do: &wrap/1

  def wrap_twice(value), do: fn _x -> [value, value] end

  defp add_one(value), do: value + 1

  defp computed_count(options) do
    [options[:limit]]
    |> Enum.map(options[:multiply])
    |> Enum.map(options[:add])
    |> hd()
  end

  defp equal_count(first, second) when first == second, do: 1

  defp equal_count(_first, _second), do: 2

  defp function_or_lesser_count(first, second) when is_function(first) when first < second, do: 1

  defp function_or_lesser_count(_first, _second), do: 2

  defp key_count(map) when is_map(map) and map_size(map) > 1, do: map_size(map)

  defp lesser_count(first, second) when first < second, do: 1

  defp lesser_count(_first, _second), do: 2

  defp lesser_or_atom_count(first, second) when first < second when is_atom(first), do: 1

  defp lesser_or_atom_count(_first, _second), do: 2

  defp lesser_or_function_count(first, second) when first < second when is_function(first), do: 1

  defp lesser_or_function_count(_first, _second), do: 2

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

  defp same_count(function, function), do: 1

  defp same_count(_first, _second), do: 2

  # A comprehension has no line in the IR, so the fn's line is the nearest one.
  defp value_lister do
    fn last ->
      for value <- [last], do: value
    end
  end
end
