defmodule Hologram.Compiler.Bytecode.GuardChecks do
  @moduledoc false

  # The JS checks that compiled code runs on the arguments of a guard BIF, a BIF with a fail
  # label, so that it jumps there instead of calling a BIF that would raise. Building the error a
  # guard drops costs far more than the check.
  #
  # Every check mirrors the raise condition of the BIF's port in assets/js/erlang/erlang.mjs (or
  # maps.mjs for map_get/2 and is_map_key/2), so a port that gains a raise path has to update its
  # check here. FUNCTIONS in :ets._ms_compile/1 (ets.mjs) mirrors the predicates for match specs, so
  # a port that stops raising on a type has to update both.
  #
  # A check is a predicate per argument and, for some BIFs, a relation over the arguments, which
  # comes last, since it reads terms the predicates have checked. A literal argument is checked at
  # compile time: one that passes drops its part of the check, one that fails means the call
  # always raises.
  #
  # Some BIFs can raise on arguments of the right types too, like + on a float overflow. Their
  # check covers only the types, so the call keeps its try after it.

  alias Hologram.Compiler.Bytecode.Context
  alias Hologram.Compiler.Bytecode.SmallIntegers

  @type result ::
          {:exact, String.t(), Context.t()}
          | {:never_raises, Context.t()}
          | {:always_raises, Context.t()}
          | {:partial, String.t(), Context.t()}
          | :none

  @predicates %{
    {:+, 1} => [:number],
    {:-, 1} => [:number],
    {:abs, 1} => [:number],
    {:and, 2} => [:boolean, :boolean],
    {:binary_part, 3} => [:binary, :integer, :integer],
    {:bit_size, 1} => [:bitstring],
    {:bor, 2} => [:integer, :integer],
    {:byte_size, 1} => [:bitstring],
    {:ceil, 1} => [:number],
    {:div, 2} => [:integer, :nonzero_integer],
    {:element, 2} => [:integer, :tuple],
    {:floor, 1} => [:number],
    {:hd, 1} => [:nonempty_list],
    {:is_function, 2} => [:any, :non_negative_integer],
    {:is_map_key, 2} => [:any, :map],
    {:length, 1} => [:proper_list],
    {:map_get, 2} => [:any, :map],
    {:map_size, 1} => [:map],
    {:node, 1} => [:node_term],
    {:not, 1} => [:boolean],
    {:or, 2} => [:boolean, :boolean],
    {:rem, 2} => [:integer, :nonzero_integer],
    {:round, 1} => [:number],
    {:tl, 1} => [:nonempty_list],
    {:trunc, 1} => [:number],
    {:tuple_size, 1} => [:tuple],
    {:xor, 2} => [:boolean, :boolean]
  }

  # The BIFs that can raise on arguments the predicates pass: +, -, * and / on a float overflow or
  # an integer too big for a double, float/1 on such an integer, +, -, *, band/2, bnot/1, bsl/2,
  # bsr/2 and bxor/2 on a result past the BEAM's integer size limit.
  @partial_predicates %{
    {:*, 2} => [:number, :number],
    {:+, 2} => [:number, :number],
    {:-, 2} => [:number, :number],
    {:/, 2} => [:number, :nonzero_number],
    {:band, 2} => [:integer, :integer],
    {:bnot, 1} => [:integer],
    {:bsl, 2} => [:integer, :integer],
    {:bsr, 2} => [:integer, :integer],
    {:bxor, 2} => [:integer, :integer],
    {:float, 1} => [:number]
  }

  @doc """
  Returns the check of the arguments of the given guard BIF:

  - `{:exact, check_js, context}`: `check_js` is true exactly when the call doesn't raise.
  - `{:never_raises, context}`: every argument is a literal that passes, so the call can't raise.
  - `{:always_raises, context}`: a literal argument fails, so the call always raises.
  - `{:partial, check_js, context}`: the call always raises when `check_js` is false, and can
    still raise when it's true.
  - `:none`: the BIF has no check, or only a partial one that every argument passes.

  A register argument's JS comes from `Hologram.Compiler.Bytecode.Context.operand/2`. A literal
  argument goes through it only when a relation needs its JS, which interns the same constant the
  call does, so no constant is interned for the check alone.
  """
  @spec check(Context.t(), atom, [term]) :: result
  def check(context, name, args) do
    key = {name, length(args)}

    cond do
      Map.has_key?(@predicates, key) ->
        check(context, name, args, @predicates[key])

      Map.has_key?(@partial_predicates, key) ->
        partial_check(context, name, args, @partial_predicates[key])

      true ->
        :none
    end
  end

  # With every argument a literal that passes, the call can still raise, so it keeps its try alone.
  defp partial_check(context, name, args, predicates) do
    case check(context, name, args, predicates) do
      {:exact, check, new_context} -> {:partial, check, new_context}
      {:never_raises, _context} -> :none
      {:always_raises, _context} = result -> result
    end
  end

  defp check(context, name, args, predicates) do
    {values, values_context} = Enum.map_reduce(args, context, &value/2)

    with {:ok, conjuncts} <- predicate_conjuncts(values, predicates),
         {:ok, relation_conjuncts, new_context} <-
           relation_conjuncts(name, values, values_context) do
      case conjuncts ++ relation_conjuncts do
        [] -> {:never_raises, new_context}
        all -> {:exact, Enum.join(all, " && "), new_context}
      end
    else
      # No call is made, so the registers of the check aren't recorded.
      :always_raises -> {:always_raises, context}
    end
  end

  defp value({kind, term}, context) when kind in [:atom, :integer, :float, :literal],
    do: {{:literal, term}, context}

  defp value(nil, context), do: {{:literal, []}, context}

  defp value(operand, context) do
    {js, new_context} = Context.operand(context, operand)
    {{:js, js}, new_context}
  end

  defp predicate_conjuncts(values, predicates) do
    values
    |> Enum.zip(predicates)
    |> Enum.reduce_while({:ok, []}, &put_predicate_conjunct/2)
    |> then(fn
      {:ok, conjuncts} -> {:ok, Enum.reverse(conjuncts)}
      :always_raises -> :always_raises
    end)
  end

  defp put_predicate_conjunct({_value, :any}, acc), do: {:cont, acc}

  defp put_predicate_conjunct({{:literal, term}, predicate}, acc) do
    if holds?(predicate, term), do: {:cont, acc}, else: {:halt, :always_raises}
  end

  defp put_predicate_conjunct({{:js, js}, predicate}, {:ok, conjuncts}),
    do: {:cont, {:ok, [predicate_js(predicate, js) | conjuncts]}}

  # The index is an integer and the tuple a tuple here. A BigInt index compares correctly with a
  # JS number and always falls outside the tuple.
  defp relation_conjuncts(:element, [{:literal, index}, {:literal, tuple}], context) do
    if index >= 1 and index <= tuple_size(tuple), do: {:ok, [], context}, else: :always_raises
  end

  defp relation_conjuncts(:element, [{:literal, index}, {:js, tuple}], context) do
    if index >= 1,
      do: {:ok, ["Type.tupleSize(#{tuple}) >= #{SmallIntegers.literal(index)}"], context},
      else: :always_raises
  end

  defp relation_conjuncts(:element, [{:js, index}, {:literal, tuple}], context),
    do: {:ok, ["#{index} >= 1 && #{index} <= #{tuple_size(tuple)}"], context}

  defp relation_conjuncts(:element, [{:js, index}, {:js, tuple}], context),
    do: {:ok, ["#{index} >= 1 && #{index} <= Type.tupleSize(#{tuple})"], context}

  # The map is a map here. The maps:get/2 port raises badkey exactly when Type.mapGet/2 gives
  # undefined, which is when Type.mapHas/2 is false.
  defp relation_conjuncts(:map_get, [{:literal, key}, {:literal, map}], context) do
    if Map.has_key?(map, key), do: {:ok, [], context}, else: :always_raises
  end

  defp relation_conjuncts(:map_get, [key, map], context) do
    {key, key_context} = js(key, context)
    {map, new_context} = js(map, key_context)
    {:ok, ["Type.mapHas(#{map}, #{key})"], new_context}
  end

  # The binary is a binary and the start and the length are integers here. The port raises when the
  # start falls outside 0..n or the range it gives with the length does, n being the byte count.
  # A BigInt start fails start <= n before -start or n - start runs, so those see only JS numbers,
  # and a BigInt length compares correctly with them.
  defp relation_conjuncts(:binary_part, [binary, start, length], context) do
    size = byte_count(binary)
    start = bound(start)
    length = bound(length)

    [
      {start, :>=, {:known, 0}},
      {start, :<=, size},
      {length, :>=, negate(start)},
      {length, :<=, subtract(size, start)}
    ]
    |> Enum.reduce_while({:ok, []}, &put_comparison/2)
    |> then(fn
      {:ok, conjuncts} -> {:ok, Enum.reverse(conjuncts), context}
      :always_raises -> :always_raises
    end)
  end

  defp relation_conjuncts(_name, _values, context), do: {:ok, [], context}

  defp byte_count({:literal, binary}), do: {:known, byte_size(binary)}

  defp byte_count({:js, js}), do: {:js, "Bitstring.byteCount(#{js})"}

  defp bound({:literal, integer}), do: {:known, integer}

  defp bound({:js, js}), do: {:js, js}

  defp negate({:known, integer}), do: {:known, -integer}

  defp negate({:js, js}), do: {:js, "-#{js}"}

  defp subtract({:known, left}, {:known, right}), do: {:known, left - right}

  defp subtract(left, right), do: {:js, "#{bound_js(left)} - #{bound_js(right)}"}

  defp put_comparison({{:known, left}, operator, {:known, right}}, acc) do
    if apply(Kernel, operator, [left, right]), do: {:cont, acc}, else: {:halt, :always_raises}
  end

  defp put_comparison({left, operator, right}, {:ok, conjuncts}),
    do: {:cont, {:ok, ["#{bound_js(left)} #{operator} #{bound_js(right)}" | conjuncts]}}

  defp bound_js({:known, integer}), do: SmallIntegers.literal(integer)

  defp bound_js({:js, js}), do: js

  defp js({:js, js}, context), do: {js, context}

  defp js({:literal, term}, context), do: Context.constant(context, term)

  defp predicate_js(:binary, js), do: "Type.isBinary(#{js})"

  defp predicate_js(:bitstring, js), do: "Type.isBitstring(#{js})"

  defp predicate_js(:boolean, js), do: "Type.isBoolean(#{js})"

  defp predicate_js(:integer, js), do: "Type.isInteger(#{js})"

  defp predicate_js(:map, js), do: "Type.isMap(#{js})"

  defp predicate_js(:node_term, js),
    do: "(Type.isPid(#{js}) || Type.isPort(#{js}) || Type.isReference(#{js}))"

  defp predicate_js(:non_negative_integer, js), do: "Type.isInteger(#{js}) && #{js} >= 0"

  # An integer 0 is always the JS number 0, never 0n, so !== 0 is exact.
  defp predicate_js(:nonzero_integer, js), do: "Type.isInteger(#{js}) && #{js} !== 0"

  # -0.0 !== 0 is false in JS, as -0.0 is a zero divisor on the BEAM too.
  defp predicate_js(:nonzero_number, js),
    do:
      "Type.isNumber(#{js}) && " <>
        "(Type.isFloat(#{js}) ? Type.floatToNumber(#{js}) !== 0 : #{js} !== 0)"

  defp predicate_js(:nonempty_list, js), do: "Type.isNonemptyList(#{js})"

  defp predicate_js(:number, js), do: "Type.isNumber(#{js})"

  defp predicate_js(:proper_list, js), do: "Type.isProperList(#{js})"

  defp predicate_js(:tuple, js), do: "Type.isTuple(#{js})"

  defp holds?(:binary, term), do: is_binary(term)

  defp holds?(:bitstring, term), do: is_bitstring(term)

  defp holds?(:boolean, term), do: is_boolean(term)

  defp holds?(:integer, term), do: is_integer(term)

  defp holds?(:map, term), do: is_map(term)

  defp holds?(:node_term, term), do: is_pid(term) or is_port(term) or is_reference(term)

  defp holds?(:non_negative_integer, term), do: is_integer(term) and term >= 0

  defp holds?(:nonzero_integer, term), do: is_integer(term) and term != 0

  defp holds?(:nonzero_number, term), do: is_number(term) and term != 0

  defp holds?(:nonempty_list, term), do: is_list(term) and term != []

  defp holds?(:number, term), do: is_number(term)

  defp holds?(:proper_list, term), do: proper_list?(term)

  defp holds?(:tuple, term), do: is_tuple(term)

  defp proper_list?([]), do: true

  defp proper_list?([_head | tail]), do: proper_list?(tail)

  defp proper_list?(_term), do: false
end
