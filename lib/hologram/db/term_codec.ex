defmodule Hologram.DB.TermCodec do
  @moduledoc false

  @version 1

  # What a JSON integer is written for, the range of int8. Jason refuses to read one of more digits
  # than a limit, which the host app can lower, and jsonb has a limit of its own.
  @min_integer -9_223_372_036_854_775_808
  @max_integer 9_223_372_036_854_775_807

  @doc """
  Decodes the term from the JSON text `encode/1` gives, as it was put in a jsonb column or as Postgres spells it back.
  Reads every version of the encoding there has been, and raises `ArgumentError` for any other one.
  Loads no module, so a term naming modules that don't exist anymore is read too: a struct comes back as a map holding its module under `:__struct__`, and a capture as a capture of a function that may not be there. A regex comes back as the tuple `encode/1` made of it.
  """
  @spec decode(String.t()) :: any
  def decode(json) do
    [version, data] = Jason.decode!(json)

    decode(version, data)
  end

  @doc """
  Encodes the given term into the JSON text a jsonb column keeps: `[version,data]`, where data is the term in the encoding of that version.
  Takes plain data, the kind a data model or a migration op is made of. Raises `ArgumentError` for a term holding what can't be read back as it was: a pid, a port, a reference, a function that is not a capture of a named function of a given module, a bitstring that is not a binary or an improper list.
  The same term gives the same text, whatever order its maps hold their keys in.
  nil, booleans, signed 64-bit integers, lists and strings are the JSON values they are. Every other term is an object with one key, the tag saying what it is, so data that looks like a tag can't be mistaken for one:
  - a string with a NUL, which jsonb refuses, and a binary that is not valid UTF-8 are base64
  - any other integer is text, because a JSON reader limits the digits of one
  - a float is text, because jsonb reads `1.0e20` back as an integer and drops the sign of `-0.0`
  - a date, a time, a naive datetime and a UTC datetime are ISO 8601 text, or the struct they are when that text doesn't read back as the same value
  - a regex is the tuple `Hologram.Entity.Model` normalizes one to, `{:regex, source, opts}`, so no pattern is compiled on read
  - any other struct is its module's name and its fields

  The version covers the encoding alone, not the shape of the terms put through it. Version 1 is the first one.

  ## Examples

      iex> encode(%{title: {"Hologram", 1}})
      ~s'[1,{"map":[[{"atom":"title"},{"tuple":["Hologram",1]}]]}]'
  """
  @spec encode(any) :: String.t()
  def encode(term) do
    Jason.encode!([@version, encode_term(term)])
  end

  defp decode(1, data) when is_nil(data) or is_boolean(data) or is_integer(data), do: data

  defp decode(1, data) when is_binary(data), do: data

  defp decode(1, data) when is_list(data), do: Enum.map(data, &decode(1, &1))

  # The names are the ones the app's own models and migrations hold, as many as its history names.
  # sobelow_skip ["DOS.StringToAtom"]
  defp decode(1, %{"atom" => name}) do
    1
    |> decode(name)
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    |> String.to_atom()
  end

  defp decode(1, %{"binary" => base64}), do: Base.decode64!(base64)

  defp decode(1, %{"date" => iso}), do: Date.from_iso8601!(iso)

  defp decode(1, %{"datetime" => iso}) do
    {:ok, datetime, 0} = DateTime.from_iso8601(iso)

    datetime
  end

  defp decode(1, %{"float" => text}), do: String.to_float(text)

  defp decode(1, %{"function" => [module, name, arity]}) do
    decoded_module = decode(1, module)
    decoded_name = decode(1, name)

    Function.capture(decoded_module, decoded_name, arity)
  end

  defp decode(1, %{"integer" => text}), do: String.to_integer(text)

  defp decode(1, %{"map" => entries}) do
    Map.new(entries, fn [key, value] -> {decode(1, key), decode(1, value)} end)
  end

  defp decode(1, %{"naive_datetime" => iso}), do: NaiveDateTime.from_iso8601!(iso)

  defp decode(1, %{"struct" => [module, fields]}) do
    1
    |> decode(%{"map" => fields})
    |> Map.put(:__struct__, decode(1, module))
  end

  defp decode(1, %{"time" => iso}), do: Time.from_iso8601!(iso)

  defp decode(1, %{"tuple" => items}) do
    1
    |> decode(items)
    |> List.to_tuple()
  end

  defp decode(version, _data) when version != 1 do
    raise ArgumentError,
      message: "unknown version #{inspect(version)} of the term encoding"
  end

  # A text that reads back as another value, or not at all, would lose the value: a date past the
  # year 9999, microseconds its precision cuts off.
  defp encode_calendar_type(value, tag, encode_iso, decode_iso) do
    iso = encode_iso.(value)

    case decode_iso.(iso) do
      {:ok, ^value} -> %{tag => iso}
      {:ok, ^value, 0} -> %{tag => iso}
      _fallback -> encode_struct(value)
    end
  end

  defp encode_entries(map) do
    # The order an ordered iterator gives is total, unlike Enum.sort/1's, where 1 and 1.0 tie.
    map
    |> :maps.iterator(:ordered)
    |> :maps.to_list()
    |> Enum.map(fn {key, value} -> [encode_term(key), encode_term(value)] end)
  end

  defp encode_function(function) do
    info = Function.info(function)

    # A local one belongs to the version of the module it was made in.
    if info[:type] == :external do
      %{"function" => [encode_term(info[:module]), encode_term(info[:name]), info[:arity]]}
    else
      raise_not_encodable(function)
    end
  end

  defp encode_list([]), do: []

  defp encode_list([item | rest]) when is_list(rest), do: [encode_term(item) | encode_list(rest)]

  defp encode_list(_improper_list) do
    raise ArgumentError, message: "can't encode an improper list"
  end

  defp encode_struct(struct) do
    {module, fields} = Map.pop!(struct, :__struct__)

    %{"struct" => [encode_term(module), encode_entries(fields)]}
  end

  defp encode_term(term) when is_nil(term) or is_boolean(term), do: term

  defp encode_term(term) when is_integer(term) and term in @min_integer..@max_integer//1, do: term

  defp encode_term(term) when is_integer(term), do: %{"integer" => Integer.to_string(term)}

  defp encode_term(term) when is_atom(term) do
    name = Atom.to_string(term)

    %{"atom" => encode_term(name)}
  end

  defp encode_term(term) when is_binary(term) do
    if String.valid?(term) and not String.contains?(term, <<0>>) do
      term
    else
      %{"binary" => Base.encode64(term)}
    end
  end

  defp encode_term(term) when is_float(term), do: %{"float" => Float.to_string(term)}

  defp encode_term(term) when is_function(term), do: encode_function(term)

  defp encode_term(term) when is_list(term), do: encode_list(term)

  defp encode_term(term) when is_tuple(term) do
    items = Tuple.to_list(term)

    %{"tuple" => encode_list(items)}
  end

  defp encode_term(%Date{calendar: Calendar.ISO} = date) do
    encode_calendar_type(date, "date", &Date.to_iso8601/1, &Date.from_iso8601/1)
  end

  defp encode_term(%DateTime{calendar: Calendar.ISO} = datetime) do
    encode_calendar_type(
      datetime,
      "datetime",
      &DateTime.to_iso8601/1,
      &DateTime.from_iso8601/1
    )
  end

  defp encode_term(%NaiveDateTime{calendar: Calendar.ISO} = naive_datetime) do
    encode_calendar_type(
      naive_datetime,
      "naive_datetime",
      &NaiveDateTime.to_iso8601/1,
      &NaiveDateTime.from_iso8601/1
    )
  end

  defp encode_term(%Regex{} = regex) do
    encode_term({:regex, Regex.source(regex), Regex.opts(regex)})
  end

  defp encode_term(%Time{calendar: Calendar.ISO} = time) do
    encode_calendar_type(time, "time", &Time.to_iso8601/1, &Time.from_iso8601/1)
  end

  defp encode_term(term) when is_struct(term), do: encode_struct(term)

  defp encode_term(term) when is_map(term), do: %{"map" => encode_entries(term)}

  # A pid, a port, a reference or a bitstring that is not a binary.
  defp encode_term(term), do: raise_not_encodable(term)

  defp raise_not_encodable(term) do
    raise ArgumentError, message: "can't encode #{inspect(term)}"
  end
end
