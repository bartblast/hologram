defmodule Hologram.Compiler.Bytecode.Constant do
  @moduledoc false

  require Hologram.NativeRecord

  alias Hologram.Compiler.Bytecode.SmallIntegers
  alias Hologram.Compiler.Bytecode.UnsupportedError
  alias Hologram.Compiler.Encoder
  alias Hologram.NativeRecord
  alias Hologram.Regex, as: HologramRegex

  @doc """
  Encodes a BEAM literal as the JavaScript expression that builds it with the client's Type and
  Bitstring classes.

  An exported regex, which a regex literal is compiled to, comes out in the client's form (see
  `Hologram.Regex.to_client_pattern/1`).

  Map pairs are sorted, so the output doesn't depend on the hash order of large maps. An external
  fun (`fun M:F/A`) becomes the capture of that function. A native record becomes a record built
  from its definition, with its values in declaration order. Raises
  `Hologram.Compiler.Bytecode.UnsupportedError` for a local fun, pid, port or reference.
  """
  @spec encode(term) :: String.t()
  def encode(term)

  def encode(term) when is_integer(term), do: SmallIntegers.literal(term)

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

  def encode({:re_exported_pattern, _header, _source, _opts, _code} = term) do
    term
    |> HologramRegex.to_client_pattern()
    |> encode_tuple()
  end

  def encode(term) when is_tuple(term), do: encode_tuple(term)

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

  # Only external funs are BEAM literals. Interpreter is a runtime global by the time module
  # constants are evaluated.
  def encode(term) when is_function(term) do
    case Function.info(term, :type) do
      {:type, :external} ->
        info = Function.info(term)

        "Interpreter.buildFunctionCapture(#{encode(info[:module])}, #{encode(info[:name])}, #{info[:arity]})"

      {:type, :local} ->
        raise_unencodable(term)
    end
  end

  if NativeRecord.supported?() do
    # The definition carries the field names in declaration order, which is part of a record's
    # identity, and the values follow that order.
    def encode(term) when :erlang.is_record(term) do
      {module, name, exported?, pairs} = NativeRecord.to_parts(term)
      {field_names, values} = Enum.unzip(pairs)

      definition_js =
        "Type.nativeRecordDefinition(#{encode(module)}, #{encode(name)}, #{exported?}, [#{encode_all(field_names)}])"

      "Type.nativeRecord(#{definition_js}, [#{encode_all(values)}])"
    end
  end

  def encode(term), do: raise_unencodable(term)

  defp raise_unencodable(term) do
    raise UnsupportedError, message: "can't encode #{inspect(term)} as a bytecode constant"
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

  defp encode_tuple(tuple), do: "Type.tuple([#{encode_all(Tuple.to_list(tuple))}])"

  # The heads come back reversed, with the tail apart: [] for a proper list.
  defp split_improper([head | tail], reversed_heads),
    do: split_improper(tail, [head | reversed_heads])

  defp split_improper(tail, reversed_heads), do: {reversed_heads, tail}
end
