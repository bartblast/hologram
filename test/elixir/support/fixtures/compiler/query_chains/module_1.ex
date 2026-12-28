# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.QueryChains.Module1 do
  use Hologram.DB

  alias Hologram.DB
  alias Hologram.Query.Stage
  alias Hologram.Test.Fixtures.Entity.Module1, as: Entity1
  alias Hologram.Test.Fixtures.Entity.Module15, as: Entity15
  alias Hologram.Test.Fixtures.Entity.Module2, as: Entity2
  alias Hologram.Test.Fixtures.Entity.Module24, as: Entity24
  alias Hologram.Test.Fixtures.Entity.Module26, as: Entity26

  # string_sort/0 hands sort a spec its spec refuses on purpose, for the build check to refuse, and
  # rollback_sorted_secret/0 never returns, as a rollback doesn't.
  @dialyzer {:nowarn_function, rollback_sorted_secret: 0, string_sort: 0}

  @range_first 1

  @range_last 5

  def valid(min_b) do
    Entity2
    |> filter(a == true and b >= ^min_b)
    |> sort(c)
    |> take(5)
  end

  def unknown_attribute do
    Entity2
    |> filter(a == true)
    |> sort(nonexistent)
  end

  def pinned_ordering(limit), do: filter(Entity2, a > ^limit)

  def pinned_beside_mistyped(value), do: filter(Entity2, b == ^value or c == 5)

  def pinned_predicates(predicates), do: Stage.filter(Entity2, predicates)

  def take_before_pinned(predicates) do
    Entity2
    |> take(5)
    |> Stage.filter(predicates)
  end

  def pinned_alternatives(alternatives), do: filter(Entity2, ^[a: true, or: alternatives])

  def pinned_any(condition), do: filter(Entity2, ^[a: true, any: condition])

  def pinned_all(condition), do: filter(Entity2, ^[a: true, all: condition])

  def pinned_none(condition), do: filter(Entity2, ^[a: true, none: condition])

  def literal_or, do: Stage.filter(Entity2, or: {:==, "x"})

  def membership_or, do: Stage.filter(Entity2, or: [1, 2])

  def typo_operator(limit), do: Stage.filter(Entity2, b: {:typo, limit})

  def exact_search(query), do: filter(Entity2, starts_with(c, ^query, mode: :exact))

  def exact_search_on_integer(query), do: filter(Entity2, contains(b, ^query, mode: :exact))

  def runtime_mode_search(query, mode), do: filter(Entity2, ^[c: {:contains, query, mode: mode}])

  def runtime_mode_search_on_integer(query, mode),
    do: filter(Entity2, ^[b: {:contains, query, mode: mode}])

  def listed_search(query), do: filter(Entity2, ^[c: [{:contains, query, mode: :exact}]])

  def listed_search_beside_pinned(query, operator),
    do: filter(Entity2, ^[b: [{:contains, query, mode: :exact}, operator]])

  def mistyped_mode(query), do: filter(Entity2, ^[c: {:contains, query, mode: :fuzzy}])

  def search_or(query, mode), do: filter(Entity2, ^[or: {:contains, query, mode: mode}])

  def operator_any, do: Stage.filter(Entity2, any: {:>=, 2})

  def through_variable(query), do: sort(query, nonexistent)

  def through_reduce(conditions) do
    Enum.reduce(conditions, Entity2, fn condition, query -> Stage.filter(query, [condition]) end)
  end

  def server_only, do: filter(Entity15, token == "x")

  def server_only_spread do
    Entity15
    |> sort(label)
    |> filter(token == "x")
    |> take(5)
  end

  def replaced_sort do
    Entity15
    |> sort(token)
    |> sort(label)
  end

  def sort_before_cut(predicates) do
    Entity15
    |> sort(token)
    |> Stage.filter(predicates)
    |> sort(label)
  end

  def pinned_sort(spec) do
    Entity2
    |> sort(^spec)
    |> filter(nonexistent == true)
  end

  def mistyped_range, do: filter(Entity2, c in 1..5)

  def mistyped_pinned_range, do: filter(Entity2, c in ^@range_first..^@range_last)

  def mistyped_pinned_stepped_range, do: filter(Entity2, c in ^@range_first..^@range_last//1)

  def pinned_constant_range, do: filter(Entity2, b in ^@range_first..^@range_last)

  def pinned_variable_range(first), do: filter(Entity2, b in ^first..^@range_last)

  def pinned_list_of_values(value), do: filter(Entity2, b == ^[value, 1])

  def pinned_operator_list(max), do: Stage.filter(Entity2, b: [{:>, 1}, {:<, max}])

  def pinned_operator(operator), do: Stage.filter(Entity2, b: [{:>, 1}, operator])

  def pinned_date, do: filter(Entity2, c == ^~D[2024-01-01])

  def string_sort, do: Stage.sort(Entity2, "c")

  def read_branch_secret(sorted?) do
    # credo:disable-for-next-line Credo.Check.Readability.NestedFunctionCalls
    DB.read(if sorted?, do: sort(Entity15, token), else: Entity15)
  end

  def read_assigned_secret do
    # credo:disable-for-next-line Credo.Check.Readability.NestedFunctionCalls
    DB.read(_query = sort(Entity15, token))
  end

  def rollback_sorted_secret do
    Entity15
    |> sort(token)
    |> DB.rollback()
  end

  def read_sorted_secret do
    Entity15
    |> sort(token)
    |> DB.read()
  end

  def sorted_secret_in_fun, do: fn -> sort(Entity15, token) end

  def sorted_secret_handed_on do
    query = sort(Entity15, token)
    sort(query, label)
  end

  def dead_cut(predicates), do: Stage.filter(Entity1, predicates)

  def through_helper, do: sort(entity_type(), nonexistent)

  defp entity_type, do: Entity2

  def dead, do: filter(Entity1, id != nil)

  def pinned_include(spec) do
    Entity26
    |> include(^spec)
    |> take(5)
  end

  def pinned_include_entry(name) do
    Entity26
    |> include([topic, ^name])
    |> take(5)
  end

  def pinned_include_entries(name, spec) do
    Entity26
    |> include([^name, messages: ^spec])
    |> take(5)
  end

  def pinned_include_path_end(name) do
    Entity26
    |> Stage.include(messages: [:labels, name], topic: [:channel])
    |> take(5)
  end

  def pinned_include_before_cut(name, predicates) do
    Entity26
    |> include(^name)
    |> take(5)
    |> Stage.filter(predicates)
    |> sort(name)
  end

  def pinned_include_beside_unknown(name), do: include(Entity26, [nonexistent, ^name])

  def empty_include, do: Stage.include(Entity26, [])

  def sorted_after_pinned_include(name) do
    Entity26
    |> include(^name)
    |> sort(missing)
  end

  def pinned_range(first, last), do: filter(Entity2, b in ^first..^last)

  def pinned_range_end(last), do: filter(Entity2, b in 1..^last)

  def pinned_range_step_1(first, last), do: filter(Entity2, b in ^first..^last//1)

  def pinned_range_step_2(first, last), do: filter(Entity2, b in ^first..^last//2)

  def pinned_range_alternative(first), do: filter(Entity2, a == true or b in ^first..5)

  def bare_pinned_range(first, last), do: Stage.filter(Entity2, b: first..last)

  def pinned_whole_range(range), do: filter(Entity2, b in ^range)

  def pinned_range_on_boolean(last), do: filter(Entity2, a in 1..^last)

  def pinned_range_on_date(period) do
    Entity24
    |> sort(starts_on)
    |> filter(starts_on in ^period.first..^period.last)
  end

  def pinned_range_on_string(first, last), do: filter(Entity2, c in ^first..^last)

  def pinned_pagination(opts) do
    Entity2
    |> sort(c)
    |> paginate(^opts)
  end

  def trusted, do: trust(filter(Entity15, label == "x"))
end
