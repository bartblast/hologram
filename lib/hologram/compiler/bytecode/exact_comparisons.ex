defmodule Hologram.Compiler.Bytecode.ExactComparisons do
  @moduledoc false

  # The JS of exact comparisons with a constant that is checked in place, without the general
  # function. An atom term is the only object of its name, an integer term is a JS number or a
  # BigInt, depending only on its value, and every other term is an object, floats included, so
  # === is exact for both.

  alias Hologram.Compiler.Bytecode.Context
  alias Hologram.Compiler.Bytecode.SmallIntegers

  # The client's node name, NodeTable.CLIENT_NODE in assets/js/erts/node_table.mjs. OTP code compares
  # the node name with nonode@nohost to find out that the node has no distribution, which is true for
  # the client too, so in an Erlang module a comparison with that atom matches both names. In an
  # Elixir module it matches only itself.
  @client_node :hologram_client

  # The checks of a longer tuple are much longer than the general call.
  @max_tuple_size 4

  @doc """
  Returns the JS condition of an exact comparison (`=:=`, or `=/=` when negated) that has a constant
  which can be checked in place on either side: an atom, an integer, `[]`, or a tuple of at most
  #{@max_tuple_size} of them.

  Returns `:error` when neither operand is such a constant.
  """
  @spec condition(Context.t(), [term], boolean) :: {:ok, String.t(), Context.t()} | :error
  def condition(context, [left, right], negated?) do
    with :error <- compare(context, left, constant(right), negated?) do
      compare(context, right, constant(left), negated?)
    end
  end

  @doc """
  Returns the atoms that an exact comparison with the given atom matches in the context's module: the
  atom itself, and for `:nonode@nohost` in an Erlang module also the client's node name.
  """
  @spec matched_atoms(Context.t(), atom) :: [atom]
  def matched_atoms(context, :nonode@nohost) do
    if Context.names_modules?(context),
      do: [:nonode@nohost],
      else: [:nonode@nohost, @client_node]
  end

  def matched_atoms(_context, atom), do: [atom]

  # The brackets keep the check whole inside a tuple's check, which joins its parts with &&.
  defp check(context, js, :nonode@nohost, negated?) do
    {checks, new_context} =
      context
      |> matched_atoms(:nonode@nohost)
      |> Enum.map_reduce(context, fn atom, acc ->
        {constant_js, new_acc} = Context.constant(acc, atom)
        {"#{js} #{operator(negated?)} #{constant_js}", new_acc}
      end)

    joiner = if negated?, do: " && ", else: " || "
    joined_checks = Enum.join(checks, joiner)

    {if(match?([_check], checks), do: joined_checks, else: "(#{joined_checks})"), new_context}
  end

  defp check(context, js, value, negated?) when is_atom(value) do
    {constant_js, new_context} = Context.constant(context, value)
    {"#{js} #{operator(negated?)} #{constant_js}", new_context}
  end

  defp check(context, js, value, negated?) when is_integer(value),
    do: {"#{js} #{operator(negated?)} #{SmallIntegers.literal(value)}", context}

  defp check(context, js, [], false), do: {"Type.isEmptyList(#{js})", context}

  defp check(context, js, [], true), do: {"!Type.isEmptyList(#{js})", context}

  defp check(context, js, value, false) when is_tuple(value) do
    {element_checks, new_context} =
      value
      |> Tuple.to_list()
      |> Enum.with_index()
      |> Enum.map_reduce(context, fn {element, index}, acc ->
        check(acc, "Type.tupleGet(#{js}, #{index})", element, false)
      end)

    checks = [
      "Type.isTupleOfSize(#{js}, #{tuple_size(value)})" | element_checks
    ]

    {Enum.join(checks, " && "), new_context}
  end

  defp check(context, js, value, true) when is_tuple(value) do
    {check_js, new_context} = check(context, js, value, false)
    {"!(#{check_js})", new_context}
  end

  # The operand's JS is a name, so a check can repeat it.
  defp compare(context, operand, {:ok, value}, negated?) do
    {operand_js, operand_context} = Context.operand(context, operand)
    {js, new_context} = check(operand_context, operand_js, value, negated?)
    {:ok, js, new_context}
  end

  defp compare(_context, _operand, :error, _negated?), do: :error

  # The value of an operand that is a constant which can be checked in place.
  defp constant(nil), do: {:ok, []}

  defp constant({kind, value}) when kind in [:atom, :integer, :literal] do
    if simple?(value) or small_tuple?(value), do: {:ok, value}, else: :error
  end

  defp constant(_operand), do: :error

  defp operator(false), do: "==="

  defp operator(true), do: "!=="

  defp simple?(value), do: is_atom(value) or is_integer(value) or value == []

  defp small_tuple?(value) when is_tuple(value) and tuple_size(value) <= @max_tuple_size do
    value
    |> Tuple.to_list()
    |> Enum.all?(&simple?/1)
  end

  defp small_tuple?(_value), do: false
end
