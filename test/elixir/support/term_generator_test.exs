defmodule Hologram.Test.TermGeneratorTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.BytecodeRunner
  import Hologram.Test.TermGenerator

  @forms [
    "any()",
    "term()",
    "atom()",
    "boolean()",
    "integer()",
    "non_neg_integer()",
    "pos_integer()",
    "neg_integer()",
    "-3..1 bsl 10",
    "number()",
    "float()",
    "char()",
    "byte()",
    "arity()",
    "module()",
    "node()",
    "binary()",
    "nonempty_binary()",
    "bitstring()",
    "nonempty_bitstring()",
    "<<_:3, _:_*5>>",
    "list()",
    "[integer()]",
    "nonempty_list()",
    "nonempty_list(atom())",
    "maybe_improper_list()",
    "maybe_improper_list(byte(), binary())",
    "nonempty_maybe_improper_list(byte(), binary())",
    "nonempty_improper_list(atom(), binary())",
    "string()",
    "nonempty_string()",
    "iolist()",
    "iodata()",
    "tuple()",
    "{}",
    "{atom(), integer()}",
    "map()",
    "\#{}",
    "\#{a := integer(), atom() => float()}",
    "a | 7 | -2",
    "[]",
    "mfa()",
    "timeout()",
    "atom() | pid()"
  ]

  @forms_function_names Enum.map(1..length(@forms), &:"f#{&1}")

  @forms_functions @forms
                   |> Enum.zip(@forms_function_names)
                   |> Enum.map_join("\n", fn {type, name} ->
                     "-spec #{name}(#{type}) -> ok.\n#{name}(_) -> ok."
                   end)

  @forms_source """
  -module(term_generator_test_forms).
  -export([#{Enum.map_join(@forms_function_names, ", ", &"#{&1}/1")}, two/2,
           clauses/1, fun_arg/1, no_spec/3, spec_atom/1, qualified/1,
           bounded/1]).
  #{@forms_functions}
  -spec two(integer(), atom()) -> ok.
  two(_, _) -> ok.
  -spec clauses(fun()) -> ok; (atom()) -> ok.
  clauses(_) -> ok.
  -spec fun_arg(fun() | pid()) -> ok.
  fun_arg(_) -> ok.
  no_spec(_, _, _) -> ok.
  -spec spec_atom(only_in_this_spec) -> ok.
  spec_atom(_) -> ok.
  -spec term_generator_test_forms:qualified(atom()) -> ok.
  qualified(_) -> ok.
  -spec bounded(X) -> ok when X :: atom().
  bounded(_) -> ok.
  """

  @forms_binary compile_erlang(@forms_source, [:debug_info])

  defp generate!(function, count, seed, opts \\ []) do
    {:ok, calls} = generate_args(@forms_binary, function, count, seed, opts)
    calls
  end

  defp form_values(type) do
    index = Enum.find_index(@forms, &(&1 == type))
    name = Enum.at(@forms_function_names, index)

    {name, 1}
    |> generate!(200, 2284, wrong_args: false)
    |> Enum.map(fn [value] -> value end)
  end

  defp has_type?("any()", _value), do: true

  defp has_type?("term()", _value), do: true

  defp has_type?(type, value) when type in ["atom()", "module()", "node()"], do: is_atom(value)

  defp has_type?("boolean()", value), do: is_boolean(value)

  defp has_type?("integer()", value), do: is_integer(value)

  defp has_type?("non_neg_integer()", value), do: is_integer(value) and value >= 0

  defp has_type?("pos_integer()", value), do: is_integer(value) and value > 0

  defp has_type?("neg_integer()", value), do: is_integer(value) and value < 0

  defp has_type?("-3..1 bsl 10", value), do: value in -3..1024

  defp has_type?("number()", value), do: is_number(value)

  defp has_type?("float()", value), do: is_float(value)

  defp has_type?("char()", value), do: value in 0..0x10FFFF

  defp has_type?(type, value) when type in ["byte()", "arity()"], do: value in 0..255

  defp has_type?("binary()", value), do: is_binary(value) and byte_size(value) <= 8

  defp has_type?("nonempty_binary()", value), do: is_binary(value) and byte_size(value) in 1..8

  defp has_type?("bitstring()", value), do: is_bitstring(value) and bit_size(value) <= 64

  defp has_type?("nonempty_bitstring()", value),
    do: is_bitstring(value) and bit_size(value) in 1..64

  defp has_type?("<<_:3, _:_*5>>", value),
    do: is_bitstring(value) and bit_size(value) >= 3 and rem(bit_size(value) - 3, 5) == 0

  defp has_type?("list()", value), do: proper_list?(value, 0)

  defp has_type?("[integer()]", value),
    do: proper_list?(value, 0) and Enum.all?(value, &is_integer/1)

  defp has_type?("nonempty_list()", value), do: proper_list?(value, 1)

  defp has_type?("nonempty_list(atom())", value),
    do: proper_list?(value, 1) and Enum.all?(value, &is_atom/1)

  defp has_type?("maybe_improper_list()", value),
    do: is_list(value)

  defp has_type?("maybe_improper_list(byte(), binary())", value),
    do: list?(value, 0, &(&1 in 0..255), &(&1 == [] or is_binary(&1)))

  defp has_type?("nonempty_maybe_improper_list(byte(), binary())", value),
    do: list?(value, 1, &(&1 in 0..255), &(&1 == [] or is_binary(&1)))

  defp has_type?("nonempty_improper_list(atom(), binary())", value),
    do: list?(value, 1, &is_atom/1, &is_binary/1)

  defp has_type?("string()", value),
    do: proper_list?(value, 0) and Enum.all?(value, &(&1 in 0..0x10FFFF))

  defp has_type?("nonempty_string()", value),
    do: proper_list?(value, 1) and Enum.all?(value, &(&1 in 0..0x10FFFF))

  defp has_type?("iolist()", value), do: is_list(value) and iodata?(value)

  defp has_type?("iodata()", value), do: iodata?(value)

  defp has_type?("tuple()", value), do: is_tuple(value) and tuple_size(value) <= 4

  defp has_type?("{}", value), do: value == {}

  defp has_type?("{atom(), integer()}", value),
    do: match?({atom, integer} when is_atom(atom) and is_integer(integer), value)

  defp has_type?("map()", value), do: is_map(value) and map_size(value) <= 5

  defp has_type?("\#{}", value), do: value == %{}

  defp has_type?("\#{a := integer(), atom() => float()}", value) do
    is_map(value) and is_integer(value[:a]) and
      value
      |> Map.delete(:a)
      |> Enum.all?(fn {key, value} -> is_atom(key) and is_float(value) end)
  end

  defp has_type?("a | 7 | -2", value), do: value in [:a, 7, -2]

  defp has_type?("[]", value), do: value == []

  defp has_type?("mfa()", value),
    do: match?({m, f, a} when is_atom(m) and is_atom(f) and a in 0..255, value)

  defp has_type?("timeout()", value),
    do: value == :infinity or (is_integer(value) and value >= 0)

  defp has_type?("atom() | pid()", value), do: is_atom(value)

  defp proper_list?(value, min_length),
    do: list?(value, min_length, fn _element -> true end, &(&1 == []))

  # A list of at most 5 elements, at least min_length, each passing element?, whose tail passes
  # tail?.
  defp list?(value, min_length, element?, tail?) do
    is_list(value) and list?(value, 0, min_length, element?, tail?)
  end

  defp list?([element | rest], count, min_length, element?, tail?) do
    element?.(element) and list?(rest, count + 1, min_length, element?, tail?)
  end

  defp list?(tail, count, min_length, _element?, tail?) do
    count in min_length..5//1 and tail?.(tail)
  end

  defp iodata?(value) do
    :erlang.iolist_size(value)
    true
  rescue
    ArgumentError -> false
  end

  defp contains_map?(value) when is_map(value), do: true

  defp contains_map?([head | tail]), do: contains_map?(head) or contains_map?(tail)

  defp contains_map?(value) when is_tuple(value),
    do: contains_map?(Tuple.to_list(value))

  defp contains_map?(_value), do: false

  test "the same seed gives the same args" do
    assert generate!({:two, 2}, 50, 7) == generate!({:two, 2}, 50, 7)
  end

  test "a different seed gives different args" do
    assert generate!({:two, 2}, 50, 7) != generate!({:two, 2}, 50, 8)
  end

  test "calls are distinct, so there may be fewer than asked for" do
    calls = generate!({:f4, 1}, 200, 2284, wrong_args: false)

    assert Enum.sort(calls) == [[false], [true]]
  end

  for type <- @forms do
    test "#{type} args have that type" do
      values = form_values(unquote(type))

      assert values != []
      assert Enum.reject(values, &has_type?(unquote(type), &1)) == []
    end
  end

  test "integer() args are mostly small, sometimes big" do
    values = form_values("integer()")
    {small, big} = Enum.split_with(values, &(&1 in -20..20))

    assert length(small) > length(big)
    assert Enum.any?(big, &(abs(&1) > Integer.pow(2, 32)))
  end

  test "float() args include -0.0" do
    values = form_values("float()")

    assert Enum.any?(values, &(&1 === -0.0))
  end

  test "maybe_improper_list(byte(), binary()) args are sometimes improper" do
    values = form_values("maybe_improper_list(byte(), binary())")

    assert Enum.any?(values, &(not proper_list?(&1, 0)))
  end

  test "atom() args include atoms named in the module's specs" do
    assert :only_in_this_spec in form_values("atom()")
  end

  test "atom() args don't include the is_subtype of a when constraint" do
    values = form_values("atom()")

    refute :is_subtype in values
  end

  test "char() args are sometimes past ASCII" do
    values = form_values("char()")

    assert Enum.count(values, &(&1 > 255)) >= 10
  end

  test "char() args are sometimes control chars" do
    values = form_values("char()")

    assert Enum.any?(values, &(&1 < 32))
  end

  test "a spec written with the module name is found" do
    calls = generate!({:qualified, 1}, 50, 2284, wrong_args: false)

    assert Enum.all?(calls, fn [value] -> is_atom(value) end)
  end

  test "a union with a pid() alternative never yields a pid" do
    values = form_values("atom() | pid()")

    assert Enum.all?(values, &is_atom/1)
  end

  test "an arg whose type is fun() alone makes the function unsupported" do
    assert generate_args(@forms_binary, {:fun_arg, 1}, 10, 2284) == {:unsupported, :fun}
  end

  test "spec clauses with unsupported args are dropped" do
    calls = generate!({:clauses, 1}, 50, 2284, wrong_args: false)

    assert Enum.all?(calls, fn [value] -> is_atom(value) end)
  end

  test "a function without a spec gets term() args" do
    calls = generate!({:no_spec, 3}, 50, 2284)

    assert length(calls) > 1
    assert Enum.all?(calls, &(length(&1) == 3))
  end

  test "term() args contain no maps" do
    values = form_values("term()")

    assert length(values) > 100
    refute Enum.any?(values, &contains_map?/1)
  end

  test "some calls get a wrong arg by default" do
    calls = generate!({:f7, 1}, 200, 2284)

    assert Enum.any?(calls, fn [value] -> not (is_integer(value) and value > 0) end)
  end

  test "a module without debug info raises" do
    binary = compile_erlang(@forms_source)

    assert_raise ArgumentError, "can't read the specs of the binary, it has no debug info", fn ->
      generate_args(binary, {:two, 2}, 10, 2284)
    end
  end
end
