defmodule Hologram.Test.ErrorArgs do
  @moduledoc """
  Args for the tests that compare the error messages of failing calls in the browser with the ones on
  the BEAM.
  """

  # Some of the values are improper lists on purpose.
  @dialyzer {:no_improper_lists, random_args: 3, values: 0}

  # Picked so that each check an error formatter makes of an arg gets values on both of its sides: the
  # types, the ranges, proper and improper lists, and the valid and the invalid options.
  @values [
    nil,
    true,
    :a,
    :latin1,
    :port,
    :process,
    :safe,
    :second,
    :utf8,
    -1,
    0,
    1,
    2,
    300,
    2 ** 70,
    1.5,
    "",
    "(",
    "a+",
    "ab",
    "é",
    "~s ~B",
    <<255>>,
    <<1::3>>,
    [],
    [-1],
    [0],
    [0x110000],
    ~c"a=b",
    ~c"ab",
    [1 | 2],
    [:a | :b],
    [:a, 1],
    [:global, :bogus],
    [:safe],
    [[1], "a"],
    ["a", ""],
    [a: 1],
    [args: [1]],
    [{1, 2}, {3, 4}],
    {},
    {1},
    {0, 1},
    {1, 2},
    {1, 2, 3},
    {1, 2, 3, 4},
    {:a, [1]},
    {:spawn, ~c"x"},
    {{2026, 1, 1}, {1, 2, 3}},
    {{2026, 13, 1}, {1, 2, 3}},
    %{},
    %{a: 1},
    &Kernel.is_atom/1,
    &Kernel.+/2
  ]

  @doc """
  Returns the given number of arg lists of a function, each with random values. They depend only on the
  function and the extra values, which are picked from too, so they are the same in each run and on each
  OTP version.
  """
  @spec random_args(mfa, pos_integer, [term]) :: [[term]]
  def random_args({_module, _name, arity} = mfa, count, extra_values \\ []) do
    values = List.to_tuple(@values ++ extra_values)
    seed = :rand.seed_s(:exsss, :erlang.phash2(mfa))

    {args_lists, _seed} =
      Enum.map_reduce(1..count, seed, fn _index, seed ->
        Enum.map_reduce(1..arity, seed, fn _arg_index, seed ->
          {position, seed} = :rand.uniform_s(tuple_size(values), seed)
          {elem(values, position - 1), seed}
        end)
      end)

    args_lists
  end

  @doc """
  Returns the values that the random args are picked from.
  """
  @spec values() :: [term]
  def values, do: @values
end
