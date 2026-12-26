defmodule Hologram.Runtime.Serializer do
  @moduledoc false

  # TODO: consider moving to Hologram.Transport (transport/adapter layer) when splitting up Hologram.Runtime

  require Hologram.NativeRecord

  alias Hologram.Compiler.Encoder
  alias Hologram.Entity
  alias Hologram.NativeRecord
  alias Hologram.Reflection
  alias Hologram.Regex, as: HologramRegex
  alias Hologram.Runtime.Deserializer

  @delimiter Deserializer.delimiter()

  # Terms are stored in this format too, so a new version is also added to @stored_versions in
  # Hologram.Runtime.Deserializer, and no version ever leaves that list.
  @version 4

  @opening "[#{@version},"

  @doc """
  Serializes the given term into the JSON the client's deserializer reads: `[version,data]`, where
  data is the term in Hologram's serialization format.

  Returns `{:ok, json}`, or `{:error, message}` when the term holds something the format can't
  carry: a function that is not a named function capture.

  Values of attributes declared server_only never reach the output: every entity struct in the
  term, at any nesting depth, has them replaced with the `Hologram.Entity.ServerOnly` placeholder
  first.

  ## Examples

      iex> serialize(:abc)
      {:ok, ~s'[4,"aabc"]'}
  """
  @spec serialize(any) :: {:ok, String.t()} | {:error, String.t()}
  def serialize(term) do
    {:ok, serialize!(term)}
  rescue
    error in ArgumentError ->
      {:error, error.message}
  end

  @doc """
  Serializes the given term into the JSON the client's deserializer reads, raising `ArgumentError`
  when the term holds something the format can't carry: a function that is not a named function
  capture.

  Values of attributes declared server_only never reach the output, as with `serialize/1`.

  An exported regex, which a regex with the E modifier holds as its pattern, is written in the
  client's form (see `Hologram.Regex.to_client_pattern/1`). Any other regex is written with its
  parsed form under the "p" key of its map, which is left out when the parser doesn't handle it.

  A bitstring that is a valid string is written as the string itself, any other one as hex. The JSON is
  written directly as iodata rather than built as a tree of maps for an encoder to walk, so a
  collection costs no map and no sorting of its keys.

  ## Examples

      iex> serialize!(%{name: "Hologram"})
      ~s'[4,{"t":"m","d":[["aname","sHologram"]]}]'
  """
  @spec serialize!(any) :: String.t()
  def serialize!(term) do
    term
    |> Entity.strip_server_only_deep()
    |> serialize_versioned(:client)
  end

  @doc """
  Serializes the given term into the JSON text a jsonb column keeps, in the format of
  `serialize!/1`. `Hologram.Runtime.Deserializer.deserialize_stored/1` reads it back.

  Raises `ArgumentError` for a term holding what can't be read back as it was: a pid, a port, a
  reference, a function that is not a capture of a named function of a given module, an atom or a
  capture with a NUL in its name, or a capture with the format's delimiter in its name.

  Differs from what the client gets in that:
  - values of attributes declared server_only are kept
  - a string with a NUL, which jsonb refuses, is written as hex
  - a regex is written as the tuple `Hologram.Entity.Model` normalizes one to,
    `{:regex, source, opts}`, so no pattern is compiled on read
  - the module of a capture is always written as the whole atom, like ":Elixir.Calendar.ISO"

  The entries of a map are written in no fixed order, so equal terms can give different texts.

  ## Examples

      iex> serialize_for_storage!(%{format: ~r/@/i})
      ~s'[4,{"t":"m","d":[["aformat",{"t":"t","d":["aregex","s@",{"t":"l","d":["acaseless"]}]}]]}]'
  """
  @spec serialize_for_storage!(any) :: String.t()
  def serialize_for_storage!(term) do
    serialize_versioned(term, :storage)
  end

  # A capture of a module's function, &Mod.fun/arity, is external. A capture of a function of the
  # module it is written in, &fun/arity, is local, and named after that function. An anonymous
  # function is local too, with a name like "-my_fun/2-fun-0-", so a "-" alone isn't enough to tell
  # it apart from a function like --/2.
  defp named_function?(function_info) do
    case function_info[:type] do
      :external ->
        true

      :local ->
        function_name = Atom.to_string(function_info[:name])
        not (String.starts_with?(function_name, "-") and String.contains?(function_name, "/"))
    end
  end

  defp raise_not_storable(term) do
    raise ArgumentError, message: "can't encode #{inspect(term)}"
  end

  defp serialize_bitstring(bitstring) do
    leftover_bit_count = rem(bit_size(bitstring), 8)
    full_byte_count = div(bit_size(bitstring), 8)

    <<full_bytes::binary-size(^full_byte_count), leftover_bits::bitstring>> = bitstring

    # The client holds leftover bits at the high end of the last byte.
    padding_bit_count = rem(8 - leftover_bit_count, 8)
    bytes = <<full_bytes::binary, leftover_bits::bitstring, 0::size(padding_bit_count)>>

    hex = Base.encode16(bytes, case: :lower)

    serialize_string("b#{leftover_bit_count}#{hex}")
  end

  defp serialize_capture(function_info, target) do
    module_str = serialize_capture_module(function_info[:module], target)
    function_str = Atom.to_string(function_info[:name])
    arity_str = Integer.to_string(function_info[:arity])

    serialize_string("c#{module_str}#{@delimiter}#{function_str}#{@delimiter}#{arity_str}")
  end

  defp serialize_capture_module(module, :client) do
    if Reflection.elixir_module?(module) do
      Reflection.module_name(module)
    else
      ":#{module}"
    end
  end

  # The whole atom, whether the module exists or not, so any name is read back as it was.
  defp serialize_capture_module(module, :storage), do: ":" <> Atom.to_string(module)

  defp serialize_function(function, :client) do
    function_info = Function.info(function)

    if named_function?(function_info) do
      serialize_capture(function_info, :client)
    else
      raise ArgumentError,
        message: "term contains a function that is not a named function capture"
    end
  end

  defp serialize_function(function, :storage) do
    function_info = Function.info(function)

    # A local one belongs to the version of the module it was made in.
    if function_info[:type] == :external and storable_capture_name?(function_info[:module]) and
         storable_capture_name?(function_info[:name]) do
      serialize_capture(function_info, :storage)
    else
      raise_not_storable(function)
    end
  end

  # Written as the node, then the fields the external term format writes for the identifier.
  defp serialize_identifier(prefix, identifier, fields) do
    node_str =
      identifier
      |> node()
      |> Atom.to_string()

    fields_str = Enum.join(fields, ",")

    serialize_string("#{prefix}#{node_str}#{@delimiter}#{fields_str}")
  end

  # Returns the items' iodata and the list's tag: "l" for a list that ends in [], "il" for an
  # improper list, whose last tail is written as its last item. Found in the same walk, so an
  # improper list costs no extra pass.
  defp serialize_list_items([], _target), do: {[], "l"}

  defp serialize_list_items([item | rest], target) do
    serialized_item = serialize_term(item, target)

    case rest do
      [] ->
        {[serialized_item], "l"}

      [_head | _tail] ->
        {serialized_rest, tag} = serialize_list_items(rest, target)
        {[serialized_item, "," | serialized_rest], tag}

      tail ->
        {[serialized_item, ",", serialize_term(tail, target)], "il"}
    end
  end

  defp serialize_map(map, target) do
    [~s'{"t":"m","d":[', serialize_map_entries(map, target), "]}"]
  end

  defp serialize_map_entries(map, target) do
    map
    |> Map.to_list()
    |> Enum.map_intersperse(",", &serialize_map_entry(&1, target))
  end

  defp serialize_map_entry({key, value}, target) do
    ["[", serialize_term(key, target), ",", serialize_term(value, target), "]"]
  end

  defp serialize_reference(reference) do
    {node_str, creation, id_words} =
      reference
      |> :erlang.term_to_binary(minor_version: 2)
      |> Encoder.parse_reference_binary()

    serialized_node = serialize_string("j#{node_str}")
    serialized_id_words = Enum.map_intersperse(id_words, ",", &Integer.to_string/1)

    [
      ~s'{"t":"r","n":',
      serialized_node,
      ~s',"c":',
      Integer.to_string(creation),
      ~s',"i":[',
      serialized_id_words,
      "]}"
    ]
  end

  defp serialize_string(string) do
    Jason.encode_to_iodata!(string)
  end

  # The format has no form for these that can be read back once the runtime that made them is gone.
  defp serialize_term(term, :storage) when is_pid(term) or is_port(term) or is_reference(term) do
    raise_not_storable(term)
  end

  defp serialize_term(%Regex{} = regex, :storage) do
    serialize_term({:regex, Regex.source(regex), Regex.opts(regex)}, :storage)
  end

  defp serialize_term(
         %Regex{
           opts: opts,
           re_pattern: {:re_pattern, _captures, _unicode, _crlf, _ref},
           source: source
         } = regex,
         :client
       ) do
    case HologramRegex.to_parsed_json(source, opts) do
      {:ok, parsed} ->
        [~s'{"t":"m","d":[', serialize_map_entries(regex, :client), ~s'],"p":', parsed, "}"]

      :error ->
        serialize_map(regex, :client)
    end
  end

  defp serialize_term(term, target) when is_atom(term) do
    name = Atom.to_string(term)

    # jsonb refuses a NUL, and the format has no hex form for atoms.
    if target == :storage and String.contains?(name, <<0>>) do
      raise_not_storable(term)
    end

    serialize_string("a" <> name)
  end

  defp serialize_term(term, target) when is_binary(term) do
    if String.valid?(term) and (target == :client or not String.contains?(term, <<0>>)) do
      serialize_string("s" <> term)
    else
      serialize_bitstring(term)
    end
  end

  defp serialize_term(term, _target) when is_bitstring(term) do
    serialize_bitstring(term)
  end

  defp serialize_term(term, _target) when is_float(term) do
    ["\"f", Float.to_string(term), "\""]
  end

  defp serialize_term(term, target) when is_function(term) do
    serialize_function(term, target)
  end

  defp serialize_term(term, _target) when is_integer(term) do
    ["\"i", Integer.to_string(term), "\""]
  end

  defp serialize_term(term, target) when is_list(term) do
    {serialized_items, tag} = serialize_list_items(term, target)
    [~s'{"t":"', tag, ~s'","d":[', serialized_items, "]}"]
  end

  defp serialize_term(term, target) when is_map(term), do: serialize_map(term, target)

  defp serialize_term(term, _target) when is_pid(term) do
    serialize_identifier("p", term, Encoder.pid_fields(term))
  end

  defp serialize_term(term, _target) when is_port(term) do
    serialize_identifier("o", term, Encoder.port_fields(term))
  end

  if NativeRecord.supported?() do
    # Pairs keep the declaration order, which is part of a record's identity.
    defp serialize_term(term, target) when :erlang.is_record(term) do
      {module, name, exported?, pairs} = NativeRecord.to_parts(term)

      serialized_pairs =
        Enum.map_intersperse(pairs, ",", fn {field, value} ->
          ["[", serialize_term(field, target), ",", serialize_term(value, target), "]"]
        end)

      [
        ~s'{"t":"nr","m":',
        serialize_term(module, target),
        ~s',"n":',
        serialize_term(name, target),
        ~s',"e":',
        serialize_term(exported?, target),
        ~s',"d":[',
        serialized_pairs,
        "]}"
      ]
    end
  end

  defp serialize_term(term, _target) when is_reference(term) do
    serialize_reference(term)
  end

  defp serialize_term({:re_exported_pattern, _header, _source, _opts, _code} = term, :client) do
    term
    |> HologramRegex.to_client_pattern()
    |> serialize_tuple(:client)
  end

  defp serialize_term(term, target) when is_tuple(term), do: serialize_tuple(term, target)

  defp serialize_tuple(tuple, target) do
    serialized_items =
      tuple
      |> Tuple.to_list()
      |> Enum.map_intersperse(",", &serialize_term(&1, target))

    [~s'{"t":"t","d":[', serialized_items, "]}"]
  end

  defp serialize_versioned(term, target) do
    IO.iodata_to_binary([@opening, serialize_term(term, target), "]"])
  end

  defp storable_capture_name?(name) do
    name
    |> Atom.to_string()
    |> String.contains?([<<0>>, @delimiter])
    |> Kernel.not()
  end
end
