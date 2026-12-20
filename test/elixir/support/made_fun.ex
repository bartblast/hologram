defmodule Hologram.Test.MadeFun do
  @moduledoc false

  # Funs made from plain data, an arity and a tuple of outcomes, so the same fun can be built on the
  # BEAM and on the JS runtime, where this module runs compiled by the bytecode compiler. What
  # build/2 reaches calls only functions the client has.

  @max_arity 3

  @type outcome ::
          {:value, term} | :args | :ordered | {:raise, :error | :throw | :exit}

  @doc """
  Returns a fun of the given arity, whose calls each end in one of the outcomes, picked by a hash of
  the call's args, so the same args always give the same result:

    * `{:value, term}` - returns the term
    * `:args` - returns the list of args
    * `:ordered` - returns whether the first arg is less than or equal to the second one, for arity
      2 only
    * `{:raise, class}` - raises `{:made_fun, args}` with the class

  A map arg counts by its size only, since the BEAM and the client may list its entries in a
  different order, and all funs, pids, ports and refs count the same.
  """
  @spec build(0..3, tuple) :: fun
  def build(arity, outcomes)

  # Each fun closes over the outcomes alone, which outcomes/1 reads back.
  def build(0, outcomes), do: fn -> run(outcomes, []) end

  def build(1, outcomes), do: fn a -> run(outcomes, [a]) end

  def build(2, outcomes), do: fn a, b -> run(outcomes, [a, b]) end

  def build(3, outcomes), do: fn a, b, c -> run(outcomes, [a, b, c]) end

  @doc """
  Returns whether the term is a fun built by `build/2`.
  """
  @spec made?(term) :: boolean
  def made?(term) do
    is_function(term) and :erlang.fun_info(term, :module) == {:module, __MODULE__} and
      :erlang.fun_info(term, :type) == {:type, :local}
  end

  @doc """
  Returns the largest arity `build/2` takes.
  """
  @spec max_arity() :: 3
  def max_arity, do: @max_arity

  @doc """
  Returns the outcomes the fun was built with. Raises ArgumentError for a fun `build/2` didn't build.
  """
  @spec outcomes(fun) :: tuple
  def outcomes(fun) do
    if !made?(fun) do
      raise ArgumentError, "not a made-up fun: #{inspect(fun)}"
    end

    {:env, [outcomes]} = :erlang.fun_info(fun, :env)

    outcomes
  end

  defp run(outcomes, args) do
    index = rem(hash(args, 7), tuple_size(outcomes))

    outcomes
    |> elem(index)
    |> finish(args)
  end

  defp finish({:value, term}, _args), do: term

  defp finish(:args, args), do: args

  defp finish(:ordered, [a, b]), do: a <= b

  defp finish({:raise, :error}, args), do: :erlang.error({:made_fun, args})

  defp finish({:raise, :throw}, args), do: :erlang.throw({:made_fun, args})

  defp finish({:raise, :exit}, args), do: :erlang.exit({:made_fun, args})

  # Not :erlang.phash2/1, which hashes 0.0 and -0.0 alike. Each type mixes in a number of its own, so
  # values of different types with the same content, like an atom and a binary, hash apart.
  defp hash(term, acc) when is_integer(term) do
    # Kept positive, with the sign still counting.
    mix(mix(acc, 1), rem(term, 999_983) + 999_983)
  end

  defp hash(term, acc) when is_atom(term),
    do: hash(:erlang.atom_to_binary(term, :utf8), mix(acc, 2))

  # By its bits, so 0.0 and -0.0 hash apart.
  defp hash(term, acc) when is_float(term), do: hash(<<term::float>>, mix(acc, 3))

  defp hash(<<byte, rest::bitstring>>, acc), do: hash(rest, mix(acc, byte))

  defp hash(<<>>, acc), do: mix(acc, 4)

  # The last 1 to 7 bits.
  defp hash(term, acc) when is_bitstring(term) do
    size = bit_size(term)
    <<bits::size(^size)>> = term

    mix(mix(acc, size), bits)
  end

  # An improper tail goes through the clause of its own type.
  defp hash([head | tail], acc), do: hash(tail, hash(head, mix(acc, 5)))

  defp hash([], acc), do: mix(acc, 6)

  defp hash(term, acc) when is_tuple(term), do: hash(:erlang.tuple_to_list(term), mix(acc, 7))

  defp hash(term, acc) when is_map(term), do: mix(mix(acc, 8), map_size(term))

  defp hash(_term, acc), do: mix(acc, 9)

  defp mix(acc, number), do: rem(acc * 31 + number, 1_000_003)
end
