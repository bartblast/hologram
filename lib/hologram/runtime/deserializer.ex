defmodule Hologram.Runtime.Deserializer do
  @moduledoc false

  # TODO: consider moving to Hologram.Transport (transport/adapter layer) when splitting up Hologram.Runtime

  require Hologram.NativeRecord

  alias Hologram.Commons.BitstringUtils
  alias Hologram.Commons.IntegerUtils
  alias Hologram.NativeRecord
  alias Hologram.Runtime.ClientTerm
  alias Hologram.Runtime.RegexLimitError

  # This is added only to make String.to_existing_atom/1 recognize atoms that client DOM events
  # and JS interop native values can hold but the server code may never create
  @atoms_whitelist [
    # change event, select event
    :value,

    # client-side ERTS node name
    :hologram_client,

    # drag event
    :copy,
    :data,
    :data_transfer,
    :drop_effect,
    :effects_allowed,
    :file,
    :files,
    :items,
    :kind,
    :link,
    :move,
    :none,
    :path,
    :string,
    :type,
    :types,

    # keyboard event
    :alt_key,
    :code,
    :ctrl_key,
    :key,
    :meta_key,
    :repeat,
    :shift_key,

    # mouse event, mouse move event, pointer event
    :page_x,
    :page_y,

    # mouse move event
    :client_x,
    :client_y,
    :movement_x,
    :movement_y,
    :offset_x,
    :offset_y,
    :screen_x,
    :screen_y,

    # pointer event
    :mouse,
    :pen,
    :touch,
    :pointer_type,

    # JS interop native values
    :bigint,
    :function,
    :infinity,
    :nan,
    :neg_infinity,
    :number,
    :object,
    :symbol,
    :undefined
  ]

  # Can't use control characters in 0x00-0x1F (0-31) range
  # because they are escaped in JSON and result in multi-byte delimiter.
  # Can't use characters above 0x7F (128) because they mess up transmission encoding.
  # Using \x7F (DEL character) which is practically unused.
  @delimiter "\x7F"

  # A compiled regex lives outside the process heap, so no cap on the heap bounds how much memory the
  # regexes of a term take. Both limits are needed: a regex of a few bytes can compile to about 64 KB,
  # and one with named groups takes many times its source, since they add a table whose entries are
  # as wide as the longest name. Together they keep the regexes to about 50 MB (measured on OTP 29).
  @max_client_regexes 500
  @max_client_regex_bytes 1_000_000

  # The versions of the format that terms have been stored in. Rows outlive the code that wrote them,
  # so no version ever leaves this list.
  @stored_versions [4]

  @doc """
  Returns the atoms whitelist related to client DOM events and JS interop native values.
  """
  @spec atoms_whitelist :: list(atom)
  def atoms_whitelist, do: @atoms_whitelist

  @doc """
  Returns the delimiter string used for separating fields in serialized data.
  """
  @spec delimiter() :: String.t()
  def delimiter, do: @delimiter

  @doc """
  Deserializes the top-level term serialized by the client in Hologram format into Elixir terms.

  The input can be either:
  - A binary containing raw JSON that will be parsed first, then deserialized from Hologram format
  - Already JSON-decoded data in the format [version, data] where version is an integer
    and data is the serialized content in Hologram format

  Versions 1 to 4 are read. Version 4 writes a bitstring that is a valid string as the string
  itself, and any other bitstring as hex, the only form version 3 has. It also marks the plain
  JavaScript strings the format carries beside terms, like a reference's node name, with "j"
  rather than version 3's "s". It also reads a PID or port written as its node and the fields the
  external term format writes for it, beside the older form that ends in an origin.

  A function capture raises `Hologram.MisuseError`, in every version.

  This is the entry point for deserializing, which then deserializes nested structures recursively.

  Raises `Hologram.Runtime.RegexLimitError` for a term that holds more than 500 regexes,
  or more than 1,000,000 bytes of regex source in total.
  """
  @spec deserialize(binary() | list()) :: any
  def deserialize(json_or_list)

  def deserialize(json) when is_binary(json) do
    json
    |> Jason.decode!()
    |> deserialize()
  end

  def deserialize([version, data]) do
    deserialize(version, data)
  end

  @doc """
  Deserializes a term serialized by the client and pre-decoded from JSON.

  Raises `Hologram.Runtime.RegexLimitError` for a term that holds more than 500 regexes,
  or more than 1,000,000 bytes of regex source in total.
  """
  @spec deserialize(integer, map | String.t()) :: any
  def deserialize(version, data) do
    # Counts the regexes of the whole term (index 1) and the bytes of their sources (index 2).
    regex_counter = :counters.new(2, [])

    deserialize_term(version, data, {:client, regex_counter})
  end

  @doc """
  Deserializes the term from the JSON text `Hologram.Runtime.Serializer.serialize_for_storage!/1`
  gives, as it was put in a jsonb column or as Postgres spells it back.

  Reads every version of the format terms have been stored in, and raises `ArgumentError` for any
  other one.

  Only for text the server itself stored, never for what a client sends, because it creates the
  atoms it reads. Loads no module, so a term naming modules that don't exist anymore is read too:
  a struct comes back as a map holding its module under `:__struct__`, and a capture as a capture of
  a function that may not be there. A regex comes back as the tuple it was stored as,
  `{:regex, source, opts}`.

  ## Examples

      iex> deserialize_stored(~s'[4, {"d": [["atitle", "i1"]], "t": "m"}]')
      %{title: 1}
  """
  @spec deserialize_stored(String.t()) :: any
  def deserialize_stored(json) do
    [version, data] = Jason.decode!(json)

    if version not in @stored_versions do
      raise ArgumentError,
        message: "unknown version #{inspect(version)} of the stored term format"
    end

    deserialize_term(version, data, :storage)
  end

  @doc """
  Returns how many bytes the sources of all regexes in a term a client sent may take together.
  """
  @spec max_client_regex_bytes() :: pos_integer
  def max_client_regex_bytes, do: @max_client_regex_bytes

  @doc """
  Returns how many regexes a term a client sent may hold.
  """
  @spec max_client_regexes() :: pos_integer
  def max_client_regexes, do: @max_client_regexes

  defp count_regex!(regex_counter, source) do
    :counters.add(regex_counter, 1, 1)
    :counters.add(regex_counter, 2, byte_size(source))

    if :counters.get(regex_counter, 1) > @max_client_regexes do
      raise RegexLimitError,
        reason: :too_many_regexes,
        message: "the term holds more than the limit of #{@max_client_regexes} regexes"
    end

    if :counters.get(regex_counter, 2) > @max_client_regex_bytes do
      raise RegexLimitError,
        reason: :too_many_regex_bytes,
        message:
          "the term holds more than the limit of #{@max_client_regex_bytes} bytes of regexes"
    end
  end

  # A PID or port in the form the server writes since PIDs and ports follow the external term
  # format: the node, then the fields, as "<node>\x7F<field>,<field>,...". Returns nil for any other
  # form, like the older one with an origin as its third part.
  defp decode_identifier_fields(data, field_count) do
    case String.split(data, @delimiter) do
      [node, fields_str] ->
        fields =
          fields_str
          |> String.split(",")
          |> Enum.map(&IntegerUtils.parse!/1)

        if length(fields) != field_count do
          raise ArgumentError,
            message: "expected #{field_count} identifier fields, got: #{inspect(fields_str)}"
        end

        {node, fields}

      _other_form ->
        nil
    end
  end

  defp decode_identifier_segments(data) do
    [_node, segments_str, _origin] = String.split(data, @delimiter)

    segments_str
    |> String.split(",")
    |> Enum.map(&IntegerUtils.parse!/1)
  end

  defp deserialize_atom(name, {:client, _regex_counter}), do: String.to_existing_atom(name)

  # The names are the ones the app's own models and migrations hold, as many as its history names.
  # sobelow_skip ["DOS.StringToAtom"]
  defp deserialize_atom(name, :storage) do
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    String.to_atom(name)
  end

  # The module of a stored capture. Stored text has any module as the whole atom after a colon, like
  # ":Elixir.Calendar.ISO". The form without the colon, like "Calendar.ISO", is read too.
  defp deserialize_stored_module(":" <> name) do
    deserialize_atom(name, :storage)
  end

  # The names are as many as with the atoms above.
  # sobelow_skip ["DOS.ModuleConcat"]
  defp deserialize_stored_module(elixir_module) do
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    Module.concat([elixir_module])
  end

  # Builds the PID from the parts the client sends, in the Erlang external term format:
  # - 131: VERSION_NUMBER (ETF version)
  # - 88: NEW_PID_EXT tag
  # - the node name atom (see encode_node_atom/1)
  # - id::32, serial::32, creation::32 (32-bit unsigned each)
  # sobelow_skip ["Misc.BinToTerm"]
  defp deserialize_pid(node, [id, serial, creation]) do
    Enum.each([id, serial, creation], &check_field!(&1, 32))

    binary =
      <<131, 88, encode_node_atom(node)::binary, id::32, serial::32, creation::32>>

    :erlang.binary_to_term(binary, [:safe])
  end

  # Builds the port from the parts the client sends, in the Erlang external term format:
  # - 131: VERSION_NUMBER (ETF version)
  # - 120: V4_PORT_EXT tag
  # - the node name atom (see encode_node_atom/1)
  # - id::64: port id (64-bit unsigned)
  # - creation::32: creation number (32-bit unsigned)
  # sobelow_skip ["Misc.BinToTerm"]
  defp deserialize_port(node, [id, creation]) do
    check_field!(id, 64)
    check_field!(creation, 32)

    binary = <<131, 120, encode_node_atom(node)::binary, id::64, creation::32>>

    :erlang.binary_to_term(binary, [:safe])
  end

  # A binary field keeps only the low bits of a number that doesn't fit, which would give another
  # identifier, so such a number is refused.
  defp check_field!(field, bits) do
    if field < 0 or field >= Bitwise.bsl(1, bits) do
      raise ArgumentError, message: "identifier field out of range: #{field}"
    end
  end

  # The node name as an atom in the external term format: SMALL_ATOM_UTF8_EXT (119) with an 8-bit
  # length, or ATOM_UTF8_EXT (118) with a 16-bit one for a name over 255 bytes, which an atom of at
  # most 255 characters can be. A name over 255 characters makes binary_to_term/2 raise
  # ArgumentError.
  defp encode_node_atom(node) when byte_size(node) <= 255 do
    <<119, byte_size(node)::8, node::binary>>
  end

  defp encode_node_atom(node), do: <<118, byte_size(node)::16, node::binary>>

  # Builds the reference from the parts the client sends, in the Erlang external term format:
  # - 131: VERSION_NUMBER (ETF version)
  # - 90: NEWER_REFERENCE_EXT tag
  # - len::16: number of ID words (16-bit unsigned)
  # - the node name atom (see encode_node_atom/1)
  # - creation::32: creation number (32-bit unsigned)
  # - id_words_binary::binary: ID words, each 32-bit big-endian
  # sobelow_skip ["Misc.BinToTerm"]
  defp deserialize_reference(node, creation, id_words) do
    len = length(id_words)
    id_words_binary = for word <- id_words, into: <<>>, do: <<word::32>>

    binary =
      <<131, 90, len::16, encode_node_atom(node)::binary, creation::32, id_words_binary::binary>>

    :erlang.binary_to_term(binary, [:safe])
  end

  defp deserialize_term(
         4,
         %{"t" => "r", "n" => "j" <> node, "c" => creation, "i" => id_words},
         _source
       ) do
    deserialize_reference(node, creation, id_words)
  end

  defp deserialize_term(
         3,
         %{"t" => "r", "n" => "s" <> node, "c" => creation, "i" => id_words},
         _source
       ) do
    deserialize_reference(node, creation, id_words)
  end

  defp deserialize_term(version, "a" <> value, source) when version in [4, 3, 2] do
    deserialize_atom(value, source)
  end

  defp deserialize_term(version, "b", _source) when version in [4, 3, 2] do
    ""
  end

  defp deserialize_term(version, "b0" <> <<hex::binary>>, _source) when version in [4, 3, 2] do
    Base.decode16!(hex, case: :lower)
  end

  defp deserialize_term(version, "b" <> <<leftover_bits::binary-size(1), hex::binary>>, _source)
       when version in [4, 3, 2] do
    bytes = Base.decode16!(hex, case: :lower)
    leftover_bit_count = String.to_integer(leftover_bits)
    full_byte_count = byte_size(bytes) - 1

    <<full_bytes::binary-size(^full_byte_count), left_aligned_leftover_byte::integer>> = bytes
    right_aligned_leftover_byte = Bitwise.bsr(left_aligned_leftover_byte, 8 - leftover_bit_count)
    <<full_bytes::binary, right_aligned_leftover_byte::size(leftover_bit_count)>>
  end

  defp deserialize_term(version, "c" <> _data, {:client, _regex_counter})
       when version in [4, 3, 2] do
    ClientTerm.refuse_capture!()
  end

  defp deserialize_term(version, "c" <> data, :storage) when version in [4, 3, 2] do
    [module_str, function_str, arity_str] = String.split(data, @delimiter)

    module = deserialize_stored_module(module_str)
    function = deserialize_atom(function_str, :storage)
    arity = IntegerUtils.parse!(arity_str)

    Function.capture(module, function, arity)
  end

  defp deserialize_term(version, "f" <> value, _source) when version in [4, 3, 2] do
    value
    |> Float.parse()
    |> elem(0)
  end

  defp deserialize_term(version, "i" <> value, _source) when version in [4, 3, 2] do
    IntegerUtils.parse!(value)
  end

  # The last item is the list's last tail, so it takes at least 2. Only version 4 writes one.
  defp deserialize_term(4, %{"t" => "il", "d" => [_item, _tail | _rest] = data}, source) do
    {items, [tail]} =
      data
      |> Enum.map(&deserialize_term(4, &1, source))
      |> Enum.split(-1)

    items ++ tail
  end

  if NativeRecord.supported?() do
    # Pairs give the declaration order. Only version 4 writes a record. A forged one, like one with
    # a duplicate field, raises what :records.create/4 raises for it.
    defp deserialize_term(
           4,
           %{"t" => "nr", "m" => module, "n" => name, "e" => exported?, "d" => pairs},
           source
         ) do
      deserialized_pairs =
        Enum.map(pairs, fn [field, value] ->
          {deserialize_term(4, field, source), deserialize_term(4, value, source)}
        end)

      module = deserialize_term(4, module, source)
      name = deserialize_term(4, name, source)
      exported? = deserialize_term(4, exported?, source)

      NativeRecord.from_parts(module, name, exported?, deserialized_pairs)
    end
  end

  defp deserialize_term(version, %{"t" => "l", "d" => data}, source) when version in [4, 3, 2] do
    Enum.map(data, &deserialize_term(version, &1, source))
  end

  defp deserialize_term(version, %{"t" => "m", "d" => data}, source) when version in [4, 3, 2] do
    data
    |> Enum.map(fn [key, value] ->
      {deserialize_term(version, key, source), deserialize_term(version, value, source)}
    end)
    |> Enum.into(%{})
    |> maybe_sanitize(source)
    |> maybe_recompile_regex(source)
  end

  defp deserialize_term(version, "o" <> data, _source) when version in [4, 3, 2] do
    case version == 4 && decode_identifier_fields(data, 2) do
      {node, fields} ->
        deserialize_port(node, fields)

      _older_form ->
        [major, minor] = decode_identifier_segments(data)
        IEx.Helpers.port(major, minor)
    end
  end

  defp deserialize_term(version, "p" <> data, _source) when version in [4, 3, 2] do
    case version == 4 && decode_identifier_fields(data, 3) do
      {node, fields} ->
        deserialize_pid(node, fields)

      _older_form ->
        [x, y, z] = decode_identifier_segments(data)
        IEx.Helpers.pid(x, y, z)
    end
  end

  defp deserialize_term(4, "s" <> string, _source) do
    string
  end

  defp deserialize_term(version, %{"t" => "t", "d" => data}, source) when version in [4, 3, 2] do
    data
    |> Enum.map(&deserialize_term(version, &1, source))
    |> List.to_tuple()
    |> maybe_recompile_exported_regex(source)
  end

  defp deserialize_term(2, "r" <> data, _source) do
    [w, x, y, z] = decode_identifier_segments(data)
    IEx.Helpers.ref(w, x, y, z)
  end

  # Terms were never stored in version 1, so only a client can send this one.
  defp deserialize_term(1, %{"type" => "anonymous_function"}, _source) do
    ClientTerm.refuse_capture!()
  end

  defp deserialize_term(1, "__atom__:" <> value, source) do
    deserialize_atom(value, source)
  end

  defp deserialize_term(1, "__binary__:" <> value, _source) do
    value
  end

  defp deserialize_term(1, %{"type" => "bitstring", "bits" => bits}, _source) do
    BitstringUtils.from_bit_list(bits)
  end

  defp deserialize_term(1, "__float__:" <> value, _source) do
    value
    |> Float.parse()
    |> elem(0)
  end

  defp deserialize_term(1, "__integer__:" <> value, _source) do
    IntegerUtils.parse!(value)
  end

  defp deserialize_term(1, %{"type" => "list", "data" => data}, source) do
    Enum.map(data, &deserialize_term(1, &1, source))
  end

  defp deserialize_term(1, %{"type" => "map", "data" => data}, source) do
    data
    |> Enum.map(fn [key, value] ->
      {deserialize_term(1, key, source), deserialize_term(1, value, source)}
    end)
    |> Enum.into(%{})
    |> maybe_sanitize(source)
  end

  defp deserialize_term(1, %{"type" => "pid", "segments" => [x, y, z]}, _source) do
    IEx.Helpers.pid(x, y, z)
  end

  defp deserialize_term(1, %{"type" => "port", "value" => value}, _source) do
    IEx.Helpers.port(value)
  end

  defp deserialize_term(1, %{"type" => "reference", "value" => value}, _source) do
    IEx.Helpers.ref(value)
  end

  defp deserialize_term(1, %{"type" => "tuple", "data" => data}, source) do
    data
    |> Enum.map(&deserialize_term(1, &1, source))
    |> List.to_tuple()
    |> maybe_recompile_exported_regex(source)
  end

  # The code of an exported regex the client sends is the client's own, which means nothing to PCRE2,
  # so the regex is exported again from its source and options. PCRE2 reads the code of its own form
  # without checking it, so a code the client sends must never get to :re.import/1.
  #
  # :re.import/1 takes a tuple whose options lack :export too, so the option is added for the
  # compilation only.
  # sobelow_skip ["DOS.Regex"]
  defp maybe_recompile_exported_regex(
         {:re_exported_pattern, _header, source, opts, _code},
         {:client, regex_counter}
       ) do
    count_regex!(regex_counter, source)

    {:ok, {:re_exported_pattern, header, ^source, _opts, code}} =
      :re.compile(source, [:export | opts])

    {:re_exported_pattern, header, source, opts, code}
  end

  defp maybe_recompile_exported_regex(tuple, _source), do: tuple

  # A Regex struct's :re_pattern references a compiled pattern that exists
  # only in the client runtime, so the struct is rebuilt by compiling its
  # source and options server-side, which also gives it the exact shape the
  # running Elixir version expects.
  #
  # The pattern is the client's, so it can be a slow one. That costs something only when the app
  # runs it, and the regex engine's match limit stops such a match early.
  # sobelow_skip ["DOS.Regex"]
  defp maybe_recompile_regex(
         %{__struct__: Regex, source: source, opts: opts},
         {:client, regex_counter}
       ) do
    count_regex!(regex_counter, source)

    {:ok, regex} = Regex.compile(source, opts)
    regex
  end

  defp maybe_recompile_regex(map, _source), do: map

  defp maybe_sanitize(map, {:client, _regex_counter}), do: ClientTerm.sanitize(map)

  defp maybe_sanitize(map, :storage), do: map
end
