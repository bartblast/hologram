defmodule Hologram.DB.CodecTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.DB.Codec

  alias Hologram.DB.Connection
  alias Hologram.Test.Fixtures.Role.Module1

  # Reaches the server outside the sandbox, for two casts the driver does. Nothing is written.
  @moduletag :database

  @uuid_binary Base.decode16!("0192b1e97a2b7c3d8e4f5a6b7c8d9e0f", case: :lower)
  @uuid_string "0192b1e9-7a2b-7c3d-8e4f-5a6b7c8d9e0f"

  # The same 128-bit number as @uuid_binary, in its id form.
  @id_string "02y1zRviSAYGVwSyzxs4q7"

  describe "decode/2" do
    test "passes nil through for any type" do
      assert decode(nil, :string) == nil
    end

    test "passes :boolean values through" do
      assert decode(true, :boolean) == true
    end

    test "passes :date values through" do
      assert decode(~D[2026-07-18], :date) == ~D[2026-07-18]
    end

    test "passes :datetime values through" do
      assert decode(~U[2026-07-18 08:30:00.123456Z], :datetime) == ~U[2026-07-18 08:30:00.123456Z]
    end

    test "decodes :enum values to existing atoms" do
      assert decode("high", :enum) == :high
    end

    test "decodes :enum labels beginning with an uppercase letter to modules" do
      assert decode("Hologram.Test.Fixtures.Role.Module1", :enum) == Module1
    end

    test "passes :float values through" do
      assert decode(1.5, :float) == 1.5
    end

    test "decodes :id values from 16-byte binaries to 22 base62 digits" do
      assert decode(@uuid_binary, :id) == @id_string
    end

    test "pads small :id values with zeros to 22 digits" do
      assert decode(<<0::128>>, :id) == "0000000000000000000000"
      assert decode(<<1::128>>, :id) == "0000000000000000000001"
    end

    test "decodes the largest :id value" do
      assert decode(<<2 ** 128 - 1::128>>, :id) == "7n42DGM5Tflk9n8mt7Fhc7"
    end

    test "passes :integer values through" do
      assert decode(9, :integer) == 9
    end

    test "passes a map through unchanged" do
      assert decode(%{"title" => 3}, :map) == %{"title" => 3}
    end

    test "passes :string values through" do
      assert decode("abc", :string) == "abc"
    end

    test "passes :time values through" do
      assert decode(~T[11:00:00.123456], :time) == ~T[11:00:00.123456]
    end

    test "decodes :uuid values from 16-byte binaries to strings" do
      assert decode(@uuid_binary, :uuid) == @uuid_string
    end
  end

  describe "decode_enum_label/1" do
    test "returns the module named by a label beginning with an uppercase letter" do
      assert decode_enum_label("Hologram.Test.Fixtures.Role.Module1") == Module1
    end

    test "returns the plain atom named by any other label" do
      assert decode_enum_label("high") == :high
    end
  end

  describe "decode_json/2" do
    test "reads nil back for any type" do
      assert decode_json(nil, :datetime) == {:ok, nil}
    end

    test "reads :boolean values back" do
      assert decode_json(false, :boolean) == {:ok, false}
    end

    test "reads :date values back from their ISO 8601 form" do
      assert decode_json("2026-07-19", :date) == {:ok, ~D[2026-07-19]}
    end

    # Date.from_iso8601/1 reads no year wider than four digits, while Date.to_iso8601/1 writes one
    # with all its digits - so a date the server stores and spells has to read back too. A wide
    # year's day is still the calendar's to judge, and its spelling still the one the server writes.
    test "reads a :date value back whatever the width of its year" do
      assert decode_json("20250-01-02", :date) == {:ok, Date.new!(20_250, 1, 2)}
      assert decode_json("-0001-01-02", :date) == {:ok, ~D[-0001-01-02]}

      date = Date.new!(20_250, 12, 31)

      assert date
             |> encode_json(:date)
             |> decode_json(:date) == {:ok, date}

      assert decode_json("10001-02-29", :date) == :error
      assert decode_json("20250-13-01", :date) == :error
      assert decode_json("010000-01-02", :date) == :error
      assert decode_json("+20250-01-02", :date) == :error
      assert decode_json("10000-1-02", :date) == :error
    end

    # A date column ends at 5874897-12-31 and holds no year below -4713, and the driver would store
    # a later day as some other one - so a wide year reads back only as far as the column reaches.
    test "reads a wide year's :date value back only as far as a date column holds" do
      assert decode_json("5874897-12-31", :date) == {:ok, Date.new!(5_874_897, 12, 31)}
      assert decode_json("5874898-01-01", :date) == :error
      assert decode_json("11761191-01-01", :date) == :error
      assert decode_json("-10000-01-02", :date) == :error
    end

    test "reads :datetime values back from their ISO 8601 form" do
      assert decode_json("2026-07-18T08:30:00.123456Z", :datetime) ==
               {:ok, ~U[2026-07-18 08:30:00.123456Z]}
    end

    test "reads a :datetime value given with an offset back as its UTC representation" do
      assert decode_json("2026-07-18T10:30:00.123456+02:00", :datetime) ==
               {:ok, ~U[2026-07-18 08:30:00.123456Z]}
    end

    test "reads :enum values back from their labels" do
      assert decode_json("high", :enum) == {:ok, :high}
    end

    test "reads :enum values that are modules back from their labels" do
      assert decode_json("Hologram.Test.Fixtures.Role.Module1", :enum) == {:ok, Module1}
    end

    test "reads :id values back as they are spelled" do
      assert decode_json(@id_string, :id) == {:ok, @id_string}
    end

    test "reads :float values back" do
      assert decode_json(2.5, :float) == {:ok, 2.5}
    end

    # Compared strictly: an integer equals the float of the same value under ==, so the
    # assertion would hold against a clause that did not convert at all.
    test "reads a whole number back as a :float value" do
      assert decode_json(2, :float) === {:ok, 2.0}
    end

    # A browser spells 6.853704104479601e19 as these digits. Converting the integer with * 1.0 gives
    # the neighbouring float before Erlang/OTP 29.1.
    test "reads a whole number of 2^64 or more back as the :float value nearest to it" do
      assert decode_json(68_537_041_044_796_010_000, :float) === {:ok, 6.853_704_104_479_601e19}
      assert decode_json(-68_537_041_044_796_010_000, :float) === {:ok, -6.853_704_104_479_601e19}
    end

    test "reads the largest float's integer back as a :float value" do
      largest = 1.797_693_134_862_315_7e308

      assert decode_json(trunc(largest), :float) === {:ok, largest}
      assert decode_json(trunc(-largest), :float) === {:ok, -largest}
    end

    # Compared strictly: -0.0 equals 0.0 under ==. The client writes negative zero as -0.0,
    # which Jason reads as the float -0.0.
    test "reads negative zero back as a :float value" do
      assert decode_json(Jason.decode!("-0.0"), :float) === {:ok, -0.0}
    end

    test "reads :integer values back" do
      assert decode_json(11, :integer) == {:ok, 11}
    end

    test "reads a map back" do
      assert decode_json(%{"title" => 3}, :map) == {:ok, %{"title" => 3}}
    end

    test "reads :string values back" do
      assert decode_json("xyz", :string) == {:ok, "xyz"}
    end

    test "reads :time values back from their ISO 8601 form" do
      assert decode_json("11:00:00", :time) == {:ok, ~T[11:00:00]}
      assert decode_json("11:00:00.123456", :time) == {:ok, ~T[11:00:00.123456]}
    end

    test "reads :uuid values back as they are spelled" do
      assert decode_json(@uuid_string, :uuid) == {:ok, @uuid_string}
    end

    test "reads back every value encode_json/2 writes" do
      values = [
        {false, :boolean},
        {~D[2026-07-19], :date},
        {~U[2026-07-18 08:30:00.123456Z], :datetime},
        {Module1, :enum},
        {2.5, :float},
        {@id_string, :id},
        {11, :integer},
        {%{"title" => 3}, :map},
        {"xyz", :string},
        {~T[11:00:00.123456], :time},
        {@uuid_string, :uuid}
      ]

      round_tripped =
        Enum.map(values, fn {value, type} ->
          {:ok, decoded} =
            value
            |> encode_json(type)
            |> Jason.encode!()
            |> Jason.decode!()
            |> decode_json(type)

          {decoded, type}
        end)

      assert round_tripped == values
    end

    # The plain inverse, taking the wire at its word - promoting to full precision is encode_json/2's
    # job, and a value read here has already been through it. What has not is a value Postgres
    # itself spelled, which strips a fraction's trailing zeros: those are normalized where they
    # are read, not here.
    test "reads a :time value back at the precision its spelling carries" do
      {:ok, whole_second} = decode_json("11:00:00", :time)
      {:ok, stripped} = decode_json("11:00:00.1", :time)
      {:ok, full} = decode_json("11:00:00.123456", :time)

      assert whole_second.microsecond == {0, 0}
      assert stripped.microsecond == {100_000, 1}
      assert full.microsecond == {123_456, 6}
    end

    # An integer with arbitrary precision cannot always become a 64-bit float, and the promotion
    # raises rather than saturating - so the refusal has to be an answer, not an exception.
    test "refuses an integer too large to be a :float value" do
      too_large =
        "9"
        |> String.duplicate(400)
        |> String.to_integer()

      assert decode_json(too_large, :float) == :error
    end

    # 2^1024 - 1 has as many digits as the largest float, and rounds past it.
    test "refuses the integers just past the largest :float value" do
      ceiling = 2 ** 1024

      for integer <- [ceiling, ceiling - 1, -ceiling, 1 - ceiling] do
        assert decode_json(integer, :float) == :error
      end
    end

    test "refuses a value that is not the type's JSON form" do
      assert decode_json("yes", :boolean) == :error
      assert decode_json("2026-13-40", :date) == :error
      assert decode_json("not a datetime", :datetime) == :error
      assert decode_json("no_such_label_for_codec_test", :enum) == :error
      assert decode_json("No.Such.Module.For.Codec.Test", :enum) == :error
      assert decode_json("2.5", :float) == :error
      assert decode_json(1, :id) == :error
      assert decode_json("1", :integer) == :error
      assert decode_json([], :map) == :error
      assert decode_json(1, :string) == :error
      assert decode_json("25:00:00", :time) == :error
      assert decode_json(1, :uuid) == :error
    end
  end

  describe "encode/2" do
    test "passes nil through for any type" do
      assert encode(nil, :string) == nil
    end

    test "passes :boolean values through" do
      assert encode(false, :boolean) == false
    end

    test "passes :date values through" do
      assert encode(~D[2026-07-19], :date) == ~D[2026-07-19]
    end

    test "keeps UTC :datetime values" do
      assert encode(~U[2026-07-18 08:30:00.123456Z], :datetime) == ~U[2026-07-18 08:30:00.123456Z]
    end

    test "normalizes non-UTC :datetime values to their UTC representation" do
      warsaw_datetime = %DateTime{
        year: 2026,
        month: 7,
        day: 18,
        hour: 10,
        minute: 30,
        second: 0,
        microsecond: {123_456, 6},
        calendar: Calendar.ISO,
        time_zone: "Europe/Warsaw",
        zone_abbr: "CEST",
        utc_offset: 3_600,
        std_offset: 3_600
      }

      assert encode(warsaw_datetime, :datetime) == ~U[2026-07-18 08:30:00.123456Z]
    end

    test "encodes :enum values to strings" do
      assert encode(:low, :enum) == "low"
    end

    test "encodes :enum values that are modules without their Elixir prefix" do
      assert encode(Module1, :enum) == "Hologram.Test.Fixtures.Role.Module1"
    end

    test "passes :float values through" do
      assert encode(2.5, :float) == 2.5
    end

    test "encodes :id values from 22 base62 digits to 16-byte binaries" do
      assert encode(@id_string, :id) == @uuid_binary
    end

    test "round trips :id values at both ends of the range" do
      for number <- [0, 1, 2 ** 128 - 1] do
        binary = <<number::128>>

        assert encode(decode(binary, :id), :id) == binary
      end
    end

    test "round trips the bytes of a UUIDv7" do
      binary = encode(Hologram.Entity.generate_id(), :id)

      assert encode(decode(binary, :id), :id) == binary
    end

    # Ids are written at a fixed width in digits that are in ASCII order, so the strings
    # sort exactly as the numbers do - and so as the time order of UUIDv7 bytes.
    test "spells :id values so that their string order is their byte order" do
      edge_binaries =
        Enum.map([0, 9, 10, 35, 36, 61, 62, 3843, 2 ** 64, 2 ** 127, 2 ** 128 - 1], &<<&1::128>>)

      random_binaries = Enum.map(1..50, fn _index -> :crypto.strong_rand_bytes(16) end)

      ids = Enum.map(edge_binaries ++ random_binaries, &decode(&1, :id))

      ids_by_bytes =
        ids
        |> Enum.map(&encode(&1, :id))
        |> Enum.sort()
        |> Enum.map(&decode(&1, :id))

      assert Enum.sort(ids) == ids_by_bytes
    end

    test "passes :integer values through" do
      assert encode(11, :integer) == 11
    end

    test "passes a map through unchanged" do
      assert encode(%{"title" => 3}, :map) == %{"title" => 3}
    end

    test "passes :string values through" do
      assert encode("xyz", :string) == "xyz"
    end

    test "promotes :time values to microsecond precision" do
      assert encode(~T[11:00:00], :time) == ~T[11:00:00.000000]
      assert encode(~T[11:00:00.1], :time) == ~T[11:00:00.100000]
      assert encode(~T[11:00:00.123456], :time) == ~T[11:00:00.123456]
    end

    test "encodes :uuid values from strings to 16-byte binaries" do
      assert encode(@uuid_string, :uuid) == @uuid_binary
    end
  end

  # The :time pass-through clauses of encode/2 and decode/2 rest on the driver speaking %Time{}
  # for a time column, which is a claim about Postgrex rather than about this module - so it is
  # checked against a real one. The parameter goes out at the precision the struct holds and the
  # column keeps it, time being microseconds since midnight at every precision.
  describe "encode/2 and decode/2 against the driver" do
    test "round-trips a :time value through a time column" do
      encoded = encode(~T[11:00:00.123456], :time)

      {:ok, %Postgrex.Result{rows: [[raw]]}} = Connection.query("SELECT $1::time", [encoded])

      assert decode(raw, :time) == ~T[11:00:00.123456]
    end

    # This is why encode/2 promotes: the column keeps no record of how few digits a value was
    # written with, so a whole second put in as {0, 0} comes back as {0, 6} and would spell
    # itself two ways depending on which side of the write it was read from.
    test "reads a whole-second :time value back at microsecond precision" do
      encoded = encode(~T[11:00:00], :time)

      {:ok, %Postgrex.Result{rows: [[raw]]}} = Connection.query("SELECT $1::time", [encoded])

      assert decode(raw, :time) == ~T[11:00:00.000000]
    end
  end

  describe "decode_wire/2" do
    test "reads an integer a JavaScript number holds exactly" do
      assert decode_wire(9_007_199_254_740_991, :integer) == {:ok, 9_007_199_254_740_991}
      assert decode_wire(-9_007_199_254_740_991, :integer) == {:ok, -9_007_199_254_740_991}
    end

    test "reads the text of an integer past what a JavaScript number holds" do
      assert decode_wire("9007199254740992", :integer) == {:ok, 9_007_199_254_740_992}
      assert decode_wire("-9007199254740993", :integer) == {:ok, -9_007_199_254_740_993}
      assert decode_wire("9223372036854775807", :integer) == {:ok, 9_223_372_036_854_775_807}
    end

    test "refuses a JSON number past what a JavaScript number holds exactly" do
      assert decode_wire(9_007_199_254_740_992, :integer) == :error
      assert decode_wire(-9_007_199_254_740_992, :integer) == :error
    end

    test "refuses text spelling an integer a number would carry" do
      assert decode_wire("5", :integer) == :error
      assert decode_wire("9007199254740991", :integer) == :error
    end

    test "refuses text that isn't the integer's one spelling" do
      assert decode_wire("+9007199254740993", :integer) == :error
      assert decode_wire("09007199254740993", :integer) == :error
      assert decode_wire("9007199254740993.0", :integer) == :error
      assert decode_wire("9007199254740993 ", :integer) == :error
      assert decode_wire("abc", :integer) == :error
    end

    test "reads the longest text of an integer a column holds" do
      assert decode_wire("-9223372036854775808", :integer) == {:ok, -9_223_372_036_854_775_808}
    end

    test "refuses text longer than any integer a column holds" do
      assert decode_wire(String.duplicate("9", 21), :integer) == :error
    end

    test "reads nil as nil" do
      assert decode_wire(nil, :integer) == {:ok, nil}
    end

    test "refuses a float for an integer" do
      assert decode_wire(1.5, :integer) == :error
    end

    test "reads any other type as decode_json/2 does" do
      assert decode_wire("2026-01-02", :date) == {:ok, ~D[2026-01-02]}
      assert decode_wire(3, :float) == {:ok, 3.0}
    end
  end

  describe "encode_json/2" do
    test "passes nil through for any type" do
      assert encode_json(nil, :datetime) == nil
    end

    test "passes :boolean values through" do
      assert encode_json(false, :boolean) == false
    end

    test "encodes :date values as ISO 8601 strings" do
      assert encode_json(~D[2026-07-19], :date) == "2026-07-19"
    end

    test "encodes :datetime values as ISO 8601 strings" do
      assert encode_json(~U[2026-07-18 08:30:00.123456Z], :datetime) ==
               "2026-07-18T08:30:00.123456Z"
    end

    test "normalizes non-UTC :datetime values to their UTC representation" do
      warsaw_datetime = %DateTime{
        year: 2026,
        month: 7,
        day: 18,
        hour: 10,
        minute: 30,
        second: 0,
        microsecond: {123_456, 6},
        calendar: Calendar.ISO,
        time_zone: "Europe/Warsaw",
        zone_abbr: "CEST",
        utc_offset: 3_600,
        std_offset: 3_600
      }

      assert encode_json(warsaw_datetime, :datetime) == "2026-07-18T08:30:00.123456Z"
    end

    test "encodes :enum values to their labels" do
      assert encode_json(:low, :enum) == "low"
    end

    test "encodes :enum values that are modules without their Elixir prefix" do
      assert encode_json(Module1, :enum) == "Hologram.Test.Fixtures.Role.Module1"
    end

    test "passes :float values through" do
      assert encode_json(2.5, :float) == 2.5
    end

    test "keeps :id values as they are spelled" do
      assert encode_json(@id_string, :id) == @id_string
    end

    test "passes :integer values through" do
      assert encode_json(11, :integer) == 11
    end

    test "passes a map through unchanged" do
      assert encode_json(%{"title" => 3}, :map) == %{"title" => 3}
    end

    test "passes :string values through" do
      assert encode_json("xyz", :string) == "xyz"
    end

    # One time of day is one wire spelling, always six fractional digits - the client compares
    # times of day as the plain strings they are, so a value written with fewer digits and left
    # that way would be a second spelling of a time the server already has.
    test "encodes :time values as ISO 8601 strings at full precision" do
      assert encode_json(~T[11:00:00], :time) == "11:00:00.000000"
      assert encode_json(~T[11:00:00.1], :time) == "11:00:00.100000"
      assert encode_json(~T[11:00:00.123456], :time) == "11:00:00.123456"
    end

    test "keeps :uuid values as canonical strings" do
      assert encode_json(@uuid_string, :uuid) == @uuid_string
    end

    test "encodes every admitted type into a term Jason accepts" do
      values = [
        {false, :boolean},
        {~D[2026-07-19], :date},
        {~U[2026-07-18 08:30:00.123456Z], :datetime},
        {Module1, :enum},
        {2.5, :float},
        {@id_string, :id},
        {11, :integer},
        {%{"title" => 3}, :map},
        {"xyz", :string},
        {~T[11:00:00.123456], :time},
        {@uuid_string, :uuid}
      ]

      encoded = Enum.map(values, fn {value, type} -> encode_json(value, type) end)

      assert Jason.encode!(encoded) ==
               ~s([false,"2026-07-19","2026-07-18T08:30:00.123456Z","Hologram.Test.Fixtures.Role.Module1",2.5,"#{@id_string}",11,{"title":3},"xyz","11:00:00.123456","#{@uuid_string}"])
    end
  end

  describe "encode_wire/2" do
    test "spells an integer a JavaScript number holds exactly as a number" do
      assert encode_wire(9_007_199_254_740_991, :integer) == 9_007_199_254_740_991
      assert encode_wire(-9_007_199_254_740_991, :integer) == -9_007_199_254_740_991
    end

    test "spells an integer past what a JavaScript number holds as its decimal text" do
      assert encode_wire(9_007_199_254_740_992, :integer) == "9007199254740992"
      assert encode_wire(-9_007_199_254_740_993, :integer) == "-9007199254740993"
    end

    test "is read back by decode_wire/2" do
      for value <- [0, 9_007_199_254_740_991, 9_007_199_254_740_993, -9_223_372_036_854_775_808] do
        encoded = encode_wire(value, :integer)

        assert decode_wire(encoded, :integer) == {:ok, value}
      end
    end

    test "passes nil through" do
      assert encode_wire(nil, :integer) == nil
    end

    test "spells any other type as encode_json/2 does" do
      assert encode_wire(~D[2026-01-02], :date) == "2026-01-02"
      assert encode_wire(9_007_199_254_740_993, :float) == 9_007_199_254_740_993
    end
  end

  describe "encode_enum_value/1" do
    test "strips the Elixir prefix of a module" do
      assert encode_enum_value(Module1) == "Hologram.Test.Fixtures.Role.Module1"
    end

    test "keeps a plain atom as it is spelled" do
      assert encode_enum_value(:high) == "high"
    end
  end

  describe "storable_date?/1" do
    test "takes the first and last day a date column holds" do
      assert storable_date?(Date.new!(-4713, 11, 24))
      assert storable_date?(Date.new!(5_874_897, 12, 31))
    end

    test "refuses the day before the first and the day after the last" do
      refute storable_date?(Date.new!(-4713, 11, 23))
      refute storable_date?(Date.new!(5_874_898, 1, 1))
    end

    test "refuses a date in another calendar, which the driver can't encode" do
      refute storable_date?(%{~D[2026-01-01] | calendar: Hologram.Test.OtherCalendar})
    end
  end

  describe "storable_datetime?/1" do
    test "takes the first and last instant" do
      assert storable_datetime?(~U[-4713-11-24 00:00:00.000000Z])
      assert storable_datetime?(~U[9999-12-31 23:59:59.999999Z])
    end

    test "refuses one microsecond before the first and after the last" do
      refute storable_datetime?(~U[-4713-11-23 23:59:59.999999Z])
      refute storable_datetime?(%{~U[0000-01-01 00:00:00.000000Z] | year: 10_000})
    end

    test "judges the instant the offsets give" do
      assert storable_datetime?(%{~U[9999-12-31 23:59:59Z] | utc_offset: 3600})
      refute storable_datetime?(%{~U[9999-12-31 23:59:59Z] | utc_offset: -3600})
    end

    test "refuses offsets that aren't integers" do
      refute storable_datetime?(%{~U[2026-07-17 12:00:00Z] | utc_offset: "0"})
      refute storable_datetime?(%{~U[2026-07-17 12:00:00Z] | std_offset: 3600.5})
    end
  end
end
