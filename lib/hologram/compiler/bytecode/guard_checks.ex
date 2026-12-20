defmodule Hologram.Compiler.Bytecode.GuardChecks do
  @moduledoc false

  # The JS checks that compiled code runs on the arguments of a guard BIF, a BIF with a fail
  # label, so that it jumps there instead of calling a BIF that would raise. Building the error a
  # guard drops costs far more than the check.
  #
  # Every check mirrors the raise condition of the BIF's port in assets/js/erlang/erlang.mjs, so a
  # port that gains a raise path has to update its check here.
  #
  # A check is a predicate per argument and, for some BIFs, a relation over the arguments, which
  # comes last, since it reads terms the predicates have checked. A literal argument is checked at
  # compile time: one that passes drops its part of the check, one that fails means the call
  # always raises.

  alias Hologram.Compiler.Bytecode.Context
  alias Hologram.Compiler.Bytecode.SmallIntegers

  @type result ::
          {:exact, String.t(), Context.t()}
          | {:never_raises, Context.t()}
          | {:always_raises, Context.t()}
          | :none

  @predicates %{
    {:element, 2} => [:integer, :tuple],
    {:hd, 1} => [:nonempty_list],
    {:length, 1} => [:proper_list],
    {:tl, 1} => [:nonempty_list],
    {:tuple_size, 1} => [:tuple]
  }

  @doc """
  Returns the check of the arguments of the given guard BIF:

  - `{:exact, check_js, context}`: `check_js` is true exactly when the call doesn't raise.
  - `{:never_raises, context}`: every argument is a literal that passes, so the call can't raise.
  - `{:always_raises, context}`: a literal argument fails, so the call always raises.
  - `:none`: the BIF has no check.

  A register argument's JS comes from `Hologram.Compiler.Bytecode.Context.operand/2`. A literal
  argument never goes through it, so no constant is interned for the check.
  """
  @spec check(Context.t(), atom, [term]) :: result
  def check(context, name, args) do
    case Map.fetch(@predicates, {name, length(args)}) do
      {:ok, predicates} -> check(context, name, args, predicates)
      :error -> :none
    end
  end

  defp check(context, name, args, predicates) do
    {values, new_context} = Enum.map_reduce(args, context, &value/2)

    with {:ok, conjuncts} <- predicate_conjuncts(values, predicates),
         {:ok, relation_conjuncts} <- relation_conjuncts(name, values) do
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

  defp put_predicate_conjunct({{:literal, term}, predicate}, acc) do
    if holds?(predicate, term), do: {:cont, acc}, else: {:halt, :always_raises}
  end

  defp put_predicate_conjunct({{:js, js}, predicate}, {:ok, conjuncts}),
    do: {:cont, {:ok, [predicate_js(predicate, js) | conjuncts]}}

  # The index is an integer and the tuple a tuple here. A BigInt index compares correctly with a
  # JS number and always falls outside the tuple.
  defp relation_conjuncts(:element, [{:literal, index}, {:literal, tuple}]) do
    if index >= 1 and index <= tuple_size(tuple), do: {:ok, []}, else: :always_raises
  end

  defp relation_conjuncts(:element, [{:literal, index}, {:js, tuple}]) do
    if index >= 1,
      do: {:ok, ["Type.tupleSize(#{tuple}) >= #{SmallIntegers.literal(index)}"]},
      else: :always_raises
  end

  defp relation_conjuncts(:element, [{:js, index}, {:literal, tuple}]),
    do: {:ok, ["#{index} >= 1 && #{index} <= #{tuple_size(tuple)}"]}

  defp relation_conjuncts(:element, [{:js, index}, {:js, tuple}]),
    do: {:ok, ["#{index} >= 1 && #{index} <= Type.tupleSize(#{tuple})"]}

  defp relation_conjuncts(_name, _values), do: {:ok, []}

  defp predicate_js(:integer, js), do: "Type.isInteger(#{js})"

  defp predicate_js(:nonempty_list, js), do: "Type.isList(#{js}) && !Type.isEmptyList(#{js})"

  defp predicate_js(:proper_list, js), do: "Type.isProperList(#{js})"

  defp predicate_js(:tuple, js), do: "Type.isTuple(#{js})"

  defp holds?(:integer, term), do: is_integer(term)

  defp holds?(:nonempty_list, term), do: is_list(term) and term != []

  defp holds?(:proper_list, term), do: proper_list?(term)

  defp holds?(:tuple, term), do: is_tuple(term)

  defp proper_list?([]), do: true

  defp proper_list?([_head | tail]), do: proper_list?(tail)

  defp proper_list?(_term), do: false
end
