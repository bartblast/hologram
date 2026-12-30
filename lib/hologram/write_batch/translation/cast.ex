defmodule Hologram.WriteBatch.Translation.Cast do
  @moduledoc false

  # A value a write built against an older model carried, cast the way the column holding it was
  # cast when the attribute's type changed since (see `Hologram.DB.DDL.cast_class/2`): a date to
  # the instant its day starts, an integer to a float, a float to the integer PostgreSQL rounds it
  # to, a text to the number it spells, an instant to its day, and anything to its text, an enum
  # value to its label. A value the column's cast would refuse is refused, and so is a value of a
  # pair no column is cast between.
  #
  # The column was cast by PostgreSQL, so a value is read and spelled the way PostgreSQL reads and
  # spells it, in UTC, where every instant is kept. A text is read by the same rules the pre-flight
  # check reads one by, which err towards refusing.

  alias Hologram.DB.Codec
  alias Hologram.Entity.Validator

  # int8's bounds: the first value below it and the first above, both powers of two a float holds
  # exactly, which PostgreSQL's float8 to int8 cast compares against.
  @int8_floor -9_223_372_036_854_775_808
  @int8_ceiling 9_223_372_036_854_775_808
  @int8_max_digits 19

  @float8_max_magnitude Decimal.new("1.7976931348623157e308")
  @float8_min_magnitude Decimal.new("4.9406564584124654e-324")

  # The pre-flight check's rules for a text read as a number (see `DDL.cast_check_statement/4`).
  @float8_text_length_limit 2000
  @float_regex ~r/\A\s*([+-]?)(?:([0-9]+)(?:\.([0-9]*))?|\.([0-9]+))(?:[eE]([+-]?[0-9]+))?\s*\z/

  # The digits after the leading zeros don't start with one, or the regex would try every way to split a
  # long run of zeros between the two.
  @integer_regex ~r/\A\s*([+-]?)0*(0|[1-9][0-9]*)\s*\z/

  @long_exponent_regex ~r/[eE][+-]?[0-9]{4,}\s*\z/

  # The exponents float8's text is spelled without one between, as printf's %g does.
  @fixed_exponents -4..14

  @doc """
  Returns the given value, as the wire carries a value of the given type, cast to the other given
  type and spelled as the wire carries a value of that one. Returns `:error` for a value the
  column's cast would refuse, for one that isn't a value of the type it is cast from, and for a
  pair of types no column is cast between.

  The given options are those of the attribute the value was written for, whose enum values a value
  of an enum has to be one of.
  """
  @spec value(any, atom, atom, keyword) :: {:ok, any} | :error
  def value(value, from_type, to_type, from_opts \\ [])

  def value(nil, _from_type, _to_type, _from_opts), do: {:ok, nil}

  def value(value, from_type, to_type, from_opts) do
    with {:ok, decoded} <- decode(value, from_type, from_opts) do
      cast(decoded, from_type, to_type)
    end
  end

  # An enum value is cast by its label, the text its column holds, so it isn't read as an atom.
  defp decode(label, :enum, opts) when is_binary(label) do
    labels =
      opts
      |> Keyword.get(:values, [])
      |> Enum.map(&Codec.encode_enum_value/1)

    if label in labels, do: {:ok, label}, else: :error
  end

  defp decode(value, type, _opts) when type in [:id, :uuid] do
    if Validator.attribute_value_valid?(value, type), do: {:ok, value}, else: :error
  end

  defp decode(value, type, _opts), do: Codec.decode_wire(value, type)

  defp cast(value, from_type, :string), do: {:ok, text(value, from_type)}

  defp cast(date, :date, :datetime) do
    datetime = DateTime.new!(date, ~T[00:00:00.000000], "Etc/UTC")

    if Codec.storable_datetime?(datetime),
      do: {:ok, Codec.encode_wire(datetime, :datetime)},
      else: :error
  end

  defp cast(datetime, :datetime, :date) do
    date = DateTime.to_date(datetime)

    {:ok, Codec.encode_wire(date, :date)}
  end

  defp cast(integer, :integer, :float), do: Codec.decode_json(integer, :float)

  defp cast(float, :float, :integer) when float >= @int8_floor and float < @int8_ceiling do
    integer = round_half_even(float)

    {:ok, Codec.encode_wire(integer, :integer)}
  end

  defp cast(text, :string, :float), do: text_to_float(text)

  defp cast(text, :string, :integer), do: text_to_integer(text)

  # The two share the uuid column, which holds the id's number.
  defp cast(id, :id, :uuid), do: {:ok, retype(id, :id, :uuid)}

  defp cast(uuid, :uuid, :id), do: {:ok, retype(uuid, :uuid, :id)}

  defp cast(_value, _from_type, _to_type), do: :error

  # PostgreSQL's rint, which rounds a half to the even neighbour.
  defp round_half_even(float) do
    whole = trunc(float)
    step = if float < 0, do: -1, else: 1

    case abs(float - whole) do
      half when half == 0.5 -> if rem(whole, 2) == 0, do: whole, else: whole + step
      fraction when fraction > 0.5 -> whole + step
      _less -> whole
    end
  end

  # A number a float holds, and no infinity or NaN, which PostgreSQL's float8 takes and the wire
  # doesn't carry. Any exponent is legal on a zero, so a zero is answered before the text's length
  # and exponent are asked about, as the pre-flight check answers it.
  defp text_to_float(text) do
    case Regex.run(@float_regex, text, capture: :all_but_first) do
      nil ->
        :error

      captures ->
        {sign, digits, scale, exponent} = number_parts(captures)

        cond do
          String.trim(digits, "0") == "" ->
            {:ok, if(sign == -1, do: -1 * 0.0, else: 0.0)}

          String.length(text) > @float8_text_length_limit or
              Regex.match?(@long_exponent_regex, text) ->
            :error

          true ->
            exponent = String.to_integer(exponent) - scale

            float_in_range(Decimal.new(sign, String.to_integer(digits), exponent))
        end
    end
  end

  # The sign, the digits, how many of them stand after the point, and the exponent, as spelled.
  defp number_parts(captures) do
    [sign, whole, fraction, bare_fraction, exponent] =
      captures ++ List.duplicate("", 5 - length(captures))

    {if(sign == "-", do: -1, else: 1), whole <> fraction <> bare_fraction,
     String.length(fraction <> bare_fraction), if(exponent == "", do: "0", else: exponent)}
  end

  defp float_in_range(number) do
    magnitude = Decimal.abs(number)

    if Decimal.gt?(magnitude, @float8_max_magnitude) or
         Decimal.lt?(magnitude, @float8_min_magnitude),
       do: :error,
       else: {:ok, number.sign * :erlang.binary_to_float("#{number.coef}.0e#{number.exp}")}
  end

  # A text of any length can be a number behind its leading zeros, so they're left out, and more
  # digits than int8 has aren't parsed, as an Elixir integer has a limit of its own, past which the
  # parse raises.
  defp text_to_integer(text) do
    with [sign, digits] <- Regex.run(@integer_regex, text, capture: :all_but_first),
         true <- byte_size(digits) <= @int8_max_digits,
         {integer, ""} when integer >= @int8_floor and integer < @int8_ceiling <-
           Integer.parse(sign <> digits) do
      {:ok, Codec.encode_wire(integer, :integer)}
    else
      _not_an_int8 -> :error
    end
  end

  # PostgreSQL's text of a value, in its ISO date style.
  defp text(true, :boolean), do: "true"

  defp text(false, :boolean), do: "false"

  defp text(date, :date), do: era(date.year, date_text(date))

  defp text(datetime, :datetime) do
    utc = Codec.encode(datetime, :datetime)

    era(utc.year, "#{date_text(utc)} #{time_text(utc)}+00")
  end

  defp text(label, :enum), do: label

  defp text(float, :float), do: float_text(float)

  defp text(id, :id), do: retype(id, :id, :uuid)

  defp text(integer, :integer), do: Integer.to_string(integer)

  defp text(string, :string), do: string

  defp text(time, :time), do: time_text(time)

  defp text(uuid, :uuid), do: uuid

  # A year before the first is counted back from it, the first year before it being 1 BC.
  defp era(year, text) when year > 0, do: text

  defp era(_year, text), do: text <> " BC"

  defp date_text(%{year: year, month: month, day: day}) do
    year = if year > 0, do: year, else: 1 - year

    "#{pad(year, 4)}-#{pad(month, 2)}-#{pad(day, 2)}"
  end

  defp time_text(%{
         hour: hour,
         minute: minute,
         second: second,
         microsecond: {microsecond, _digits}
       }) do
    fraction =
      if microsecond == 0 do
        ""
      else
        digits = pad(microsecond, 6)

        "." <> String.trim_trailing(digits, "0")
      end

    "#{pad(hour, 2)}:#{pad(minute, 2)}:#{pad(second, 2)}" <> fraction
  end

  # The shortest digits that read back as the float, spelled out between 1e-4 and 1e15 and with an
  # exponent of at least two digits past them, as PostgreSQL's float8 output does.
  defp float_text(float) do
    <<sign_bit::1, _rest::63>> = <<float::float>>
    sign = if sign_bit == 1, do: "-", else: ""

    case shortest_digits(abs(float)) do
      {"", _point} ->
        sign <> "0"

      {digits, point} when (point - 1) in @fixed_exponents ->
        sign <> fixed_text(digits, point)

      {<<first::binary-size(1), rest::binary>>, point} ->
        exponent = point - 1
        exponent_sign = if exponent < 0, do: "-", else: "+"
        mantissa = if rest == "", do: first, else: "#{first}.#{rest}"

        "#{sign}#{mantissa}e#{exponent_sign}#{pad(abs(exponent), 2)}"
    end
  end

  # The significant digits, and where the decimal point stands among them.
  defp shortest_digits(magnitude) do
    spelled = :erlang.float_to_binary(magnitude, [:short])

    {mantissa, exponent} =
      case String.split(spelled, "e") do
        [mantissa] -> {mantissa, 0}
        [mantissa, exponent] -> {mantissa, String.to_integer(exponent)}
      end

    [whole, fraction] = String.split(mantissa, ".")
    digits = whole <> fraction
    significant = String.trim_leading(digits, "0")
    point = String.length(whole) + exponent - (String.length(digits) - String.length(significant))

    {String.trim_trailing(significant, "0"), point}
  end

  defp fixed_text(digits, point) when point <= 0,
    do: "0." <> String.duplicate("0", -point) <> digits

  defp fixed_text(digits, point) when point >= byte_size(digits),
    do: digits <> String.duplicate("0", point - byte_size(digits))

  defp fixed_text(digits, point) do
    {whole, fraction} = String.split_at(digits, point)

    "#{whole}.#{fraction}"
  end

  defp pad(number, width) do
    number
    |> Integer.to_string()
    |> String.pad_leading(width, "0")
  end

  defp retype(value, from_type, to_type) do
    value
    |> Codec.encode(from_type)
    |> Codec.decode(to_type)
  end
end
