defmodule Hologram.Compiler.Bytecode.Constant do
  @moduledoc false

  alias Hologram.Compiler.Encoder

  @doc """
  Encodes a BEAM literal as the JavaScript expression that builds it with the client's Type and
  Bitstring classes.

  Map pairs are sorted, so the output doesn't depend on the hash order of large maps.
  Raises ArgumentError for a fun, pid, port or reference.
  """
  @spec encode(term) :: String.t()
  def encode(term)

  def encode(term) when is_integer(term), do: "Type.integer(#{term}n)"

  # The short form keeps -0.0 and reads back as the same double.
  def encode(term) when is_float(term) do
    "Type.float(#{:erlang.float_to_binary(term, [:short])})"
  end

  def encode(term) when is_atom(term) do
    "Type.atom(#{Encoder.encode_as_string(Atom.to_string(term))})"
  end

  def encode(term) when is_binary(term) do
    if String.valid?(term) do
      "Type.bitstring(#{Encoder.encode_as_string(term)})"
    else
      encode_hex(term)
    end
  end

  def encode(term) when is_bitstring(term), do: encode_hex(term)

  def encode(term) when is_tuple(term) do
    "Type.tuple([#{encode_all(Tuple.to_list(term))}])"
  end

  def encode(term) when is_list(term) do
    case split_improper(term, []) do
      {reversed_heads, []} ->
        "Type.list([#{encode_all(Enum.reverse(reversed_heads))}])"

      {reversed_heads, tail} ->
        "Type.improperList([#{encode_all(Enum.reverse([tail | reversed_heads]))}])"
    end
  end

  def encode(term) when is_map(term) do
    pairs_js =
      term
      |> Map.to_list()
      |> Enum.sort()
      |> Enum.map_join(", ", fn {key, value} -> "[#{encode(key)}, #{encode(value)}]" end)

    "Type.map([#{pairs_js}])"
  end

  def encode(term) do
    raise ArgumentError, "can't encode #{inspect(term)} as a bytecode constant"
  end

  defp encode_all(terms), do: Enum.map_join(terms, ", ", &encode/1)

  # The last byte is zero-padded; the second argument is the number of bits used in it, 0 when
  # it's whole.
  defp encode_hex(bitstring) do
    leftover_bit_count = rem(bit_size(bitstring), 8)
    padding = rem(8 - leftover_bit_count, 8)
    hex = Base.encode16(<<bitstring::bitstring, 0::size(padding)>>, case: :lower)

    ~s/Bitstring.fromHex("#{hex}", #{leftover_bit_count})/
  end

  # The heads come back reversed, with the tail apart: [] for a proper list.
  defp split_improper([head | tail], reversed_heads),
    do: split_improper(tail, [head | reversed_heads])

  defp split_improper(tail, reversed_heads), do: {reversed_heads, tail}
end
