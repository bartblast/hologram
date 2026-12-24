defmodule Hologram.Test.TermGeneratorTest.NoRecordsDebugInfo do
  @moduledoc false

  # A debug info backend that serves a module's forms without its record definitions.
  @spec debug_info(atom, module, [tuple], list) :: {:ok, [tuple]} | {:error, atom}
  def debug_info(:erlang_v1, _module, forms, _opts),
    do: {:ok, Enum.reject(forms, &match?({:attribute, _anno, :record, _record}, &1))}

  def debug_info(_format, _module, _forms, _opts), do: {:error, :unknown_format}
end

defmodule Hologram.Test.TermGeneratorTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.Test.BytecodeRunner
  import Hologram.Test.TermGenerator

  alias Hologram.Test.MadeFun
  alias Hologram.Test.TermGeneratorTest.NoRecordsDebugInfo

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
    "maybe_improper_list(integer(), atom() | [atom()])",
    "nonempty_maybe_improper_list(byte(), binary())",
    "nonempty_maybe_improper_list(atom(), pid())",
    "nonempty_improper_list(atom(), binary())",
    "nonempty_improper_list(integer(), term())",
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
    "\#{tag := ok, worker => pid()}",
    "a | 7 | -2",
    "[]",
    "mfa()",
    "timeout()",
    "atom() | pid()",
    "dynamic()"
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
           clauses/1, pid_arg/1, no_spec/3, spec_atom/1, qualified/1,
           bounded/1, chained/1, pair/1, chardata/1, set/1, tree/1, nested/1,
           ping/1, point/1, point_override/1, user_pid/1, unknown_remote/1,
           huge_bits/1, fixed_bits/1, atom_keys/1, literal_keys/1,
           mandatory_atom_key/1, any_fun/1, any_function/1, any_arity_fun/1,
           no_arg_fun/1, boolean_fun/1, order_fun/1, filtermap_fun/1, tuple_fun/1,
           var_fun/1, free_var_fun/1, pid_arg_fun/1, large_fun/1, pid_fun/1,
           fun_or_pid/1, fun_clauses/1, struct_key/1]).
  -record(point, {x :: integer(), y = 0, z :: atom()}).
  -type pair(A, B) :: {A, B}.
  -type tree() :: leaf | {node, tree(), tree()}.
  -type nested() :: [nested()].
  -type ping() :: stop | {ping, pong()}.
  -type pong() :: {pong, ping()}.
  -type user_pid() :: pid().
  #{@forms_functions}
  -spec two(integer(), atom()) -> ok.
  two(_, _) -> ok.
  -spec clauses(pid()) -> ok; (atom()) -> ok.
  clauses(_) -> ok.
  -spec pid_arg(pid() | port()) -> ok.
  pid_arg(_) -> ok.
  no_spec(_, _, _) -> ok.
  -spec spec_atom(only_in_this_spec) -> ok.
  spec_atom(_) -> ok.
  -spec term_generator_test_forms:qualified(atom()) -> ok.
  qualified(_) -> ok.
  -spec bounded(X) -> ok when X :: atom().
  bounded(_) -> ok.
  -spec chained(X) -> ok when X :: [Y], Y :: integer().
  chained(_) -> ok.
  -spec pair(pair(atom(), integer())) -> ok.
  pair(_) -> ok.
  -spec chardata(unicode:chardata()) -> ok.
  chardata(_) -> ok.
  -spec set(sets:set(integer())) -> ok.
  set(_) -> ok.
  -spec tree(tree()) -> ok.
  tree(_) -> ok.
  -spec nested(nested()) -> ok.
  nested(_) -> ok.
  -spec ping(ping()) -> ok.
  ping(_) -> ok.
  -spec point(#point{}) -> ok.
  point(_) -> ok.
  -spec point_override(#point{x :: 1..2}) -> ok.
  point_override(_) -> ok.
  -spec user_pid(user_pid()) -> ok.
  user_pid(_) -> ok.
  -spec unknown_remote(term_generator_test_unknown:t()) -> ok.
  unknown_remote(_) -> ok.
  -spec huge_bits(<<_:536870912>>) -> ok.
  huge_bits(_) -> ok.
  -spec fixed_bits(<<_:128>>) -> ok.
  fixed_bits(_) -> ok.
  -spec atom_keys(\#{atom() => integer()}) -> ok.
  atom_keys(_) -> ok.
  -spec literal_keys(\#{a := integer(), b := integer()}) -> ok.
  literal_keys(_) -> ok.
  -spec mandatory_atom_key(\#{atom() => integer(), atom() := float()}) -> ok.
  mandatory_atom_key(_) -> ok.
  -spec any_fun(fun()) -> ok.
  any_fun(_) -> ok.
  -spec any_function(function()) -> ok.
  any_function(_) -> ok.
  -spec any_arity_fun(fun((...) -> integer())) -> ok.
  any_arity_fun(_) -> ok.
  -spec no_arg_fun(fun(() -> integer())) -> ok.
  no_arg_fun(_) -> ok.
  -spec boolean_fun(fun((term()) -> boolean())) -> ok.
  boolean_fun(_) -> ok.
  -spec order_fun(fun((term(), term()) -> boolean())) -> ok.
  order_fun(_) -> ok.
  -spec filtermap_fun(fun((term()) -> boolean() | {true, integer()})) -> ok.
  filtermap_fun(_) -> ok.
  -spec tuple_fun(fun((term(), term(), term()) -> {atom(), integer()})) -> ok.
  tuple_fun(_) -> ok.
  -spec var_fun(fun((A) -> B)) -> ok when A :: atom(), B :: integer().
  var_fun(_) -> ok.
  -spec free_var_fun(fun((A) -> A)) -> ok.
  free_var_fun(_) -> ok.
  -spec pid_arg_fun(fun((pid()) -> integer())) -> ok.
  pid_arg_fun(_) -> ok.
  -spec large_fun(fun((term(), term(), term(), term()) -> integer())) -> ok.
  large_fun(_) -> ok.
  -spec pid_fun(fun((term()) -> pid())) -> ok.
  pid_fun(_) -> ok.
  -spec fun_or_pid(fun() | pid()) -> ok.
  fun_or_pid(_) -> ok.
  -spec fun_clauses(fun((term()) -> integer())) -> ok; (atom()) -> ok.
  fun_clauses(_) -> ok.
  -spec struct_key(\#{'__struct__' := no_module, atom() => integer()}) -> ok.
  struct_key(_) -> ok.
  """

  @forms_binary compile_erlang(@forms_source, [:debug_info])

  defp generate!(function, count, seed, opts \\ []) do
    {:ok, calls} = generate_args(@forms_binary, function, count, seed, opts)
    calls
  end

  defp values(name) do
    {name, 1}
    |> generate!(200, 2284, wrong_args: false)
    |> Enum.map(fn [value] -> value end)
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

  defp has_type?("dynamic()", _value), do: true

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

  defp has_type?("maybe_improper_list(integer(), atom() | [atom()])", value),
    do: list?(value, 0, &is_integer/1, &(&1 == [] or is_atom(&1)))

  defp has_type?("nonempty_maybe_improper_list(byte(), binary())", value),
    do: list?(value, 1, &(&1 in 0..255), &(&1 == [] or is_binary(&1)))

  defp has_type?("nonempty_maybe_improper_list(atom(), pid())", value),
    do: proper_list?(value, 1) and Enum.all?(value, &is_atom/1)

  defp has_type?("nonempty_improper_list(atom(), binary())", value),
    do: list?(value, 1, &is_atom/1, &is_binary/1)

  defp has_type?("nonempty_improper_list(integer(), term())", value),
    do: list?(value, 1, &is_integer/1, &(not is_list(&1)))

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

  defp has_type?("\#{tag := ok, worker => pid()}", value), do: value == %{tag: :ok}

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

  defp chardata?(value) when is_binary(value), do: true

  defp chardata?(value), do: list?(value, 0, &chardata_element?/1, &(&1 == [] or is_binary(&1)))

  defp chardata_element?(element) when is_integer(element), do: element in 0..0x10FFFF

  defp chardata_element?(element), do: chardata?(element)

  # A tree with at most `depth` nodes on each path.
  defp tree?(:leaf, _depth), do: true

  defp tree?({:node, left, right}, depth) when depth > 0,
    do: tree?(left, depth - 1) and tree?(right, depth - 1)

  defp tree?(_value, _depth), do: false

  defp tree_depth({:node, left, right}), do: 1 + max(tree_depth(left), tree_depth(right))

  defp tree_depth(:leaf), do: 0

  defp nested?([], _depth), do: true

  defp nested?(value, depth) when is_list(value) and depth > 0,
    do: Enum.all?(value, &nested?(&1, depth - 1))

  defp nested?(_value, _depth), do: false

  defp ping?(:stop, _depth), do: true

  defp ping?({:ping, {:pong, ping}}, depth) when depth > 0, do: ping?(ping, depth - 1)

  defp ping?(_value, _depth), do: false

  defp atom_key_count(map), do: Enum.count(map, fn {key, _value} -> is_atom(key) end)

  defp atom_key_counts(maps) do
    maps
    |> Enum.map(&atom_key_count/1)
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp contains_map?(value) when is_map(value), do: true

  defp contains_map?([head | tail]), do: contains_map?(head) or contains_map?(tail)

  defp contains_map?(value) when is_tuple(value),
    do: contains_map?(Tuple.to_list(value))

  defp contains_map?(_value), do: false

  defp arities(funs) do
    funs
    |> Enum.map(fn fun ->
      {:arity, arity} = Function.info(fun, :arity)
      arity
    end)
    |> Enum.uniq()
    |> Enum.sort()
  end

  # The distinct results of calling each fun with 30 arg lists, as {:ok, value} or {kind, reason}.
  defp call_results(funs) do
    results =
      for fun <- funs, {:arity, arity} = Function.info(fun, :arity), number <- 1..30 do
        call(fun, List.duplicate(number, arity))
      end

    Enum.uniq(results)
  end

  defp call(fun, args) do
    {:ok, apply(fun, args)}
  catch
    kind, reason -> {kind, reason}
  end

  # The outcomes of all the funs drawn for the function.
  defp drawn_outcomes(name) do
    name
    |> values()
    |> Enum.flat_map(fn fun ->
      fun
      |> MadeFun.outcomes()
      |> Tuple.to_list()
    end)
  end

  defp call_values(funs), do: for({:ok, value} <- call_results(funs), do: value)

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

  test "an arg of unsupported types alone makes the function unsupported" do
    assert generate_args(@forms_binary, {:pid_arg, 1}, 10, 2284) == {:unsupported, :pid}
  end

  for {name, arity} <- [no_arg_fun: 0, boolean_fun: 1, order_fun: 2, tuple_fun: 3] do
    test "#{name} args are made-up funs of arity #{arity}" do
      funs = values(unquote(name))

      assert Enum.all?(funs, &MadeFun.made?/1)
      assert arities(funs) == [unquote(arity)]
    end
  end

  for name <- [:any_fun, :any_function, :any_arity_fun] do
    test "#{name} args are made-up funs of every arity" do
      funs = values(unquote(name))

      assert Enum.all?(funs, &MadeFun.made?/1)
      assert arities(funs) == [0, 1, 2, 3]
    end
  end

  test "a fun's results fit a boolean() result type" do
    for name <- [:boolean_fun, :order_fun] do
      results =
        name
        |> values()
        |> call_values()

      assert Enum.sort(results) == [false, true]
    end
  end

  test "a fun's results fit a boolean() | {true, integer()} result type" do
    results =
      :filtermap_fun
      |> values()
      |> call_values()

    {booleans, pairs} = Enum.split_with(results, &is_boolean/1)

    assert Enum.sort(booleans) == [false, true]
    assert pairs != []
    assert Enum.all?(pairs, &match?({true, value} when is_integer(value), &1))
  end

  test "a fun's results fit a tuple result type" do
    results =
      :tuple_fun
      |> values()
      |> call_values()

    assert results != []

    assert Enum.all?(
             results,
             &match?({atom, integer} when is_atom(atom) and is_integer(integer), &1)
           )
  end

  test "a fun's results fit the type of a result type var" do
    results =
      :var_fun
      |> values()
      |> call_values()

    assert results != []
    assert Enum.all?(results, &is_integer/1)
  end

  test "a fun((...) -> integer()) arg returns integers" do
    results =
      :any_arity_fun
      |> values()
      |> call_values()

    assert results != []
    assert Enum.all?(results, &is_integer/1)
  end

  test "some funs returning term() return their args, the others never do" do
    for name <- [:any_fun, :any_function, :free_var_fun] do
      assert :args in drawn_outcomes(name)
    end

    for name <- [:any_arity_fun, :boolean_fun, :tuple_fun] do
      refute :args in drawn_outcomes(name)
    end
  end

  test "some calls of drawn funs raise, with each class" do
    kinds =
      :boolean_fun
      |> values()
      |> call_results()
      |> Enum.map(&elem(&1, 0))
      |> Enum.uniq()
      |> Enum.sort()

    assert kinds == [:error, :exit, :ok, :throw]
  end

  test "some funs of two args returning boolean() order their args, others don't" do
    outcomes =
      :order_fun
      |> values()
      |> Enum.map(&MadeFun.outcomes/1)

    assert {:ordered} in outcomes
    assert Enum.any?(outcomes, &(&1 != {:ordered}))
  end

  test "a fun type's own arg types may be unsupported" do
    assert arities(values(:pid_arg_fun)) == [1]
  end

  test "a fun type of more than 3 args is unsupported" do
    assert generate_args(@forms_binary, {:large_fun, 1}, 10, 2284) == {:unsupported, :fun}
  end

  test "a fun type with an unsupported result type is unsupported" do
    assert generate_args(@forms_binary, {:pid_fun, 1}, 10, 2284) == {:unsupported, :pid}
  end

  test "a union of fun() and pid() gives funs" do
    funs = values(:fun_or_pid)

    assert funs != []
    assert Enum.all?(funs, &MadeFun.made?/1)
  end

  test "spec clauses with fun args are kept" do
    values = values(:fun_clauses)

    assert Enum.any?(values, &is_function(&1, 1))
    assert Enum.any?(values, &is_atom/1)
  end

  test "the same seed gives equal funs" do
    assert generate!({:any_fun, 1}, 50, 7) == generate!({:any_fun, 1}, 50, 7)
    assert generate!({:any_fun, 1}, 50, 7) != generate!({:any_fun, 1}, 50, 8)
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

  test "term() args include maps" do
    values = form_values("term()")

    assert Enum.any?(values, &contains_map?/1)
  end

  test "\#{atom() => integer()} args hold at most one atom key" do
    assert atom_key_counts(values(:atom_keys)) == [0, 1]
  end

  test "map() args hold at most one atom key, next to other keys" do
    maps = form_values("map()")

    assert atom_key_counts(maps) == [0, 1]
    assert Enum.any?(maps, &(atom_key_count(&1) == 1 and map_size(&1) > 1))
  end

  test "a map type's literal atom keys are all kept" do
    maps = values(:literal_keys)

    assert maps != []
    assert Enum.all?(maps, &match?(%{a: _a, b: _b}, &1))
  end

  test "a map type's mandatory atom key is kept over an optional one" do
    maps = values(:mandatory_atom_key)

    assert maps != []

    assert Enum.all?(maps, fn map ->
             match?([{key, value}] when is_atom(key) and is_float(value), Map.to_list(map))
           end)
  end

  test "a map with a __struct__ key that names no struct module is drawn" do
    maps = values(:struct_key)

    assert maps != []
    assert Enum.all?(maps, &(&1 == %{__struct__: :no_module}))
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

  test "args of several functions are the same as generated one by one" do
    functions = [
      {:two, 2},
      {:chardata, 1},
      {:set, 1},
      {:pid_arg, 1},
      {:unknown_remote, 1},
      {:no_spec, 3},
      {:point, 1},
      {:tree, 1},
      {:qualified, 1}
    ]

    for opts <- [[], [wrong_args: false]] do
      expected =
        Map.new(functions, &{&1, generate_args(@forms_binary, &1, 50, 2284, opts)})

      assert {:ok, [_args | _rest]} = expected[{:chardata, 1}]
      assert expected[{:pid_arg, 1}] == {:unsupported, :pid}

      assert generate_args_by_function(@forms_binary, functions, 50, 2284, opts) == expected
    end
  end

  test "no functions give an empty map, also for a module without debug info" do
    binary = compile_erlang(@forms_source)

    assert generate_args_by_function(binary, [], 10, 2284) == %{}
  end

  test "generating args of several functions of a module without debug info raises" do
    binary = compile_erlang(@forms_source)

    assert_raise ArgumentError, "can't read the specs of the binary, it has no debug info", fn ->
      generate_args_by_function(binary, [{:two, 2}, {:chardata, 1}], 10, 2284)
    end
  end

  test "a user type's params are bound to its args" do
    values = values(:pair)

    assert values != []

    assert Enum.all?(
             values,
             &match?({atom, integer} when is_atom(atom) and is_integer(integer), &1)
           )
  end

  test "a when constraint gives its var's type, through other constraints" do
    bounded = values(:bounded)

    assert Enum.all?(bounded, &is_atom/1)

    values = values(:chained)

    assert Enum.any?(values, &(&1 != []))
    assert Enum.all?(values, &(proper_list?(&1, 0) and Enum.all?(&1, fn x -> is_integer(x) end)))
  end

  test "a remote type expands with the other module's types" do
    values = values(:chardata)

    assert Enum.any?(values, &is_binary/1)
    assert Enum.any?(values, &(is_list(&1) and Enum.any?(&1, fn element -> is_list(element) end)))
    assert Enum.all?(values, &chardata?/1)
  end

  test "an opaque remote type expands with its definition, records from its module included" do
    sets = values(:set)
    {maps, records} = Enum.split_with(sets, &is_map/1)

    assert Enum.any?(maps, &(map_size(&1) > 0))

    assert Enum.all?(
             maps,
             &Enum.all?(&1, fn entry -> match?({key, []} when is_integer(key), entry) end)
           )

    assert records != []
    assert Enum.all?(records, &(is_tuple(&1) and tuple_size(&1) == 9 and elem(&1, 0) == :set))
  end

  test "a recursive type nests in itself at most 3 times" do
    trees = values(:tree)

    assert Enum.all?(trees, &tree?(&1, 3))
    assert Enum.any?(trees, &(tree_depth(&1) == 3))
  end

  test "a recursive type through a list ends in empty lists" do
    values = values(:nested)

    assert Enum.all?(values, &nested?(&1, 3))
    assert Enum.any?(values, &match?([[_ | _] | _], &1))
  end

  test "mutually recursive types terminate" do
    values = values(:ping)

    assert Enum.all?(values, &ping?(&1, 3))
    assert Enum.any?(values, &(&1 != :stop))
  end

  test "a record type gives a tuple of its fields' types, untyped fields any()" do
    values = values(:point)

    assert values != []

    assert Enum.all?(values, fn value ->
             match?({:point, x, _y, z} when is_integer(x) and is_atom(z), value)
           end)
  end

  test "a record type's field types override the definition's" do
    values = values(:point_override)

    assert Enum.all?(values, &match?({:point, x, _y, _z} when x in 1..2, &1))
  end

  test "a bitstring type with a minimum size past the budget is unsupported" do
    assert generate_args(@forms_binary, {:huge_bits, 1}, 1, 2284) == {:unsupported, :binary}
  end

  test "a fixed-size bitstring type within the budget draws bitstrings of that size" do
    assert {:ok, args} =
             generate_args(@forms_binary, {:fixed_bits, 1}, 10, 2284, wrong_args: false)

    assert Enum.all?(args, fn [bits] -> bit_size(bits) == 128 end)
  end

  test "a user type that needs an unsupported type is unsupported" do
    assert generate_args(@forms_binary, {:user_pid, 1}, 10, 2284) == {:unsupported, :pid}
  end

  test "a remote type of a module that can't be read is unsupported" do
    assert generate_args(@forms_binary, {:unknown_remote, 1}, 10, 2284) ==
             {:unsupported, :remote_type}
  end

  test "a record type without a definition is unsupported" do
    forms =
      """
      -module(term_generator_test_no_records).
      -export([point/1]).
      -record(point, {x :: integer()}).
      -spec point(#point{}) -> ok.
      point(_) -> ok.
      """
      |> String.to_charlist()
      |> :merl.quote()

    {:ok, _module, binary} =
      :compile.noenv_forms(forms, [:binary, debug_info: {NoRecordsDebugInfo, forms}])

    assert generate_args(binary, {:point, 1}, 10, 2284) == {:unsupported, :record}
  end

  test "a call whose improper list tail keeps coming out a list is dropped" do
    source = """
    -module(term_generator_test_tails).
    -export([tails/1]).
    -spec tails(nonempty_improper_list(integer(), [] | [a] | [b] | [c] | [d] | stop)) -> ok.
    tails(_) -> ok.
    """

    binary = compile_erlang(source, [:debug_info])

    {:ok, calls} = generate_args(binary, {:tails, 1}, 500, 2284, wrong_args: false)

    assert Enum.all?(calls, fn [list] -> improper?(list) end)
  end

  defp improper?([]), do: false

  defp improper?([_head | tail]), do: improper?(tail)

  defp improper?(_tail), do: true

  test "a spec clause past the type node budget is unsupported, not expanded" do
    {time, result} =
      :timer.tc(fn -> generate_args(:erl_parse, {:normalise, 1}, 50, 2284) end, :millisecond)

    assert time < 5_000
    assert result == {:unsupported, :type_too_large}
  end
end
