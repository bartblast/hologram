defmodule Hologram.DB.TermCodecTest do
  use Hologram.Test.BasicCase, async: true

  import Hologram.DB.TermCodec

  alias Hologram.DB.Connection
  alias Hologram.Entity.Model
  alias Hologram.Migration.Value
  alias Hologram.Test.Fixtures.Entity.Module1
  alias Hologram.Test.Fixtures.Entity.Module13
  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.Entity.Module2
  alias Hologram.Test.Fixtures.Entity.Module52
  alias Hologram.Test.Fixtures.Role.Module1, as: RoleModule1

  # Reaches the server outside the sandbox, for the cast to jsonb and back. Nothing is written.
  @moduletag :database

  # Modules no code declares, so reading one back can't go through a loaded module.
  @missing_module Hologram.Test.TermCodecMissing
  @missing_struct %{__struct__: @missing_module, b: [1.0], a: {:x, "y"}}

  defp round_trip(term) do
    term
    |> encode()
    |> decode()
  end

  defp round_trip_through_jsonb(term) do
    {:ok, %Postgrex.Result{rows: [[json]]}} =
      Connection.query("SELECT ($1::text::jsonb)::text", [encode(term)])

    decode(json)
  end

  # Unlike ===, the external representation tells -0.0 from 0.0 on every OTP release.
  defp same?(term_1, term_2) do
    :erlang.term_to_binary(term_1, [:deterministic]) ==
      :erlang.term_to_binary(term_2, [:deterministic])
  end

  describe "decode/1" do
    test "reads JSON text spelled the way Postgres spells it" do
      assert decode(~s'[1, {"map": [[{"atom": "title"}, 1]]}]') == %{title: 1}
    end

    test "reads an atom that doesn't exist yet" do
      name = "Elixir.Hologram.Test.TermCodec#{System.unique_integer([:positive])}"

      assert_raise ArgumentError, fn -> String.to_existing_atom(name) end

      atom = decode(~s'[1,{"atom":"#{name}"}]')

      assert Atom.to_string(atom) == name
    end

    test "reads a struct whose module doesn't exist as a map holding the module" do
      json =
        ~s'[1,{"struct":[{"atom":"Elixir.Hologram.Test.TermCodecMissing"},[[{"atom":"a"},1]]]}]'

      assert decode(json) == %{__struct__: @missing_module, a: 1}
    end

    test "reads a capture of a function of a module that doesn't exist" do
      json =
        ~s'[1,{"function":[{"atom":"Elixir.Hologram.Test.TermCodecMissing"},{"atom":"run"},2]}]'

      assert decode(json) == Function.capture(@missing_module, :run, 2)
    end

    test "raises on an unknown version" do
      expected_msg = "unknown version 2 of the term encoding"

      assert_error ArgumentError, expected_msg, fn -> decode(~s'[2,{"atom":"a"}]') end
      assert_error ArgumentError, expected_msg, fn -> decode(~s'[2,"a"]') end
      assert_error ArgumentError, expected_msg, fn -> decode("[2,null]") end
    end
  end

  describe "decode/1, what encode/1 gave" do
    test "nil and booleans" do
      assert round_trip([nil, true, false]) === [nil, true, false]
    end

    test "atoms" do
      for atom <- [:title, :"with space", :"", :zażółć, :"a\0b", Module1, @missing_module] do
        assert round_trip(atom) === atom
      end
    end

    test "integers" do
      for integer <- [0, 1, -1, 9_223_372_036_854_775_807, -9_223_372_036_854_775_808] do
        assert round_trip(integer) === integer
      end
    end

    test "integers past the signed 64-bit ones" do
      for integer <- [
            9_223_372_036_854_775_808,
            -9_223_372_036_854_775_809,
            10 ** 2_000,
            -(10 ** 2_000)
          ] do
        assert round_trip(integer) === integer
      end
    end

    test "floats" do
      for float <- [0.0, -0.0, 1.0, -2.5, 0.1, 1.0e20, 1.0e-7, 1.0e308, 5.0e-324] do
        assert same?(round_trip(float), float)
      end
    end

    test "tells a float from the integer it equals" do
      assert round_trip([1, 1.0]) === [1, 1.0]
    end

    test "strings" do
      for string <- ["", "Hologram", "zażółć 🚀", ~s'"quoted" \\ back', "a\nb\t\e", "\u2028"] do
        assert round_trip(string) === string
      end
    end

    test "binaries jsonb doesn't take as a string" do
      for binary <- ["a\0b", <<0>>, <<255, 254>>, "abc" <> <<0xC3>>, <<0xED, 0xA0, 0x80>>] do
        assert round_trip(binary) === binary
      end
    end

    test "lists" do
      for list <- [[], [1, :a, "b"], [title: "x", done: false], ~c"abc", [[], [[]]]] do
        assert round_trip(list) === list
      end
    end

    test "tuples" do
      for tuple <- [{}, {1}, {:a, "b", {1.5, nil}}] do
        assert round_trip(tuple) === tuple
      end
    end

    test "maps" do
      for map <- [%{}, %{a: 1, b: %{c: [2]}}, %{"a" => 1, :a => 2}, %{{1, 2} => %{[] => nil}}] do
        assert round_trip(map) === map
      end
    end

    test "maps holding an integer key and the float it equals" do
      assert round_trip(%{1 => :integer, 1.0 => :float}) === %{1 => :integer, 1.0 => :float}
    end

    test "an op saying what old clients get" do
      value = %Value{
        args: [:title],
        term: {:coalesce, [{:name, [:address, :city]}, {:value, "none"}]}
      }

      for option <- [value, nil, [], :in_progress] do
        op = %{
          op: :delete_attribute,
          entity: Module1,
          name: :city,
          opts: [old_clients_get: option],
          line: 3
        }

        assert round_trip(op) === op
      end
    end

    test "dates" do
      for date <- [~D[2026-08-13], ~D[0000-01-01], ~D[-0044-03-15]] do
        assert round_trip(date) === date
      end
    end

    test "times" do
      for time <- [~T[10:11:12], ~T[10:11:12.000], ~T[10:11:12.123456]] do
        assert round_trip(time) === time
      end
    end

    test "datetimes" do
      for datetime <- [~U[2026-08-13 10:11:12Z], ~U[2026-08-13 10:11:12.120Z]] do
        assert round_trip(datetime) === datetime
      end
    end

    test "naive datetimes" do
      for naive_datetime <- [~N[2026-08-13 10:11:12], ~N[2026-08-13 10:11:12.120]] do
        assert round_trip(naive_datetime) === naive_datetime
      end
    end

    test "dates and times ISO 8601 text doesn't keep" do
      other_calendar_date = %{~D[2026-08-13] | calendar: Hologram.Test.OtherCalendar}
      cut_time = %{~T[10:11:12] | microsecond: {123_456, 3}}

      warsaw_datetime = %{
        ~U[2026-08-13 10:11:12Z]
        | std_offset: 3_600,
          time_zone: "Europe/Warsaw",
          utc_offset: 3_600,
          zone_abbr: "CEST"
      }

      far_date = Date.new!(10_000, 1, 1)
      far_datetime = %{~U[2026-08-13 10:11:12Z] | year: 10_000}
      far_naive_datetime = NaiveDateTime.new!(10_000, 1, 1, 0, 0, 0)

      for value <- [
            other_calendar_date,
            cut_time,
            warsaw_datetime,
            far_date,
            far_datetime,
            far_naive_datetime
          ] do
        assert round_trip(value) === value
      end
    end

    test "a regex, as the tuple the data model keeps of one" do
      assert round_trip(~r/^a\.b$/im) === {:regex, "^a\\.b$", Regex.opts(~r/^a\.b$/im)}
      assert round_trip(~r/@/) === {:regex, "@", []}
    end

    test "a regex in an op's options" do
      op = %{op: :add_attribute, opts: [format: ~r/@/i]}

      assert round_trip(op) === %{op: :add_attribute, opts: [format: {:regex, "@", [:caseless]}]}
    end

    test "captures of named functions of a given module" do
      for function <- [
            &String.upcase/1,
            &:lists.sort/1,
            Function.capture(@missing_module, :run?, 0)
          ] do
        assert round_trip(function) === function
      end
    end

    test "structs" do
      for struct <- [1..10//3, MapSet.new([1, :a]), URI.parse("https://hologram.page")] do
        assert round_trip(struct) === struct
      end
    end

    test "a struct whose module doesn't exist" do
      assert round_trip(@missing_struct) === @missing_struct
    end

    test "a map whose :__struct__ key doesn't hold an atom" do
      assert round_trip(%{__struct__: "Task"}) === %{__struct__: "Task"}
    end

    test "data that looks like a tag" do
      for term <- [
            %{"atom" => "title"},
            %{"binary" => "YQ=="},
            %{"map" => [["a", 1]]},
            %{"struct" => ["a", []]},
            [%{"tuple" => [1]}, ["atom", "title"]],
            [1, "data"],
            {:regex, "@", []}
          ] do
        assert round_trip(term) === term
      end
    end

    test "the term a second time" do
      json = encode([@missing_struct, ~r/@/i, ~D[2026-08-13], %{a: 1.0}])

      assert json
             |> decode()
             |> encode() == json
    end
  end

  describe "decode/1, what encode/1 gave and jsonb kept" do
    test "every kind of term" do
      term = [
        nil,
        true,
        :title,
        :"a\0b",
        9_223_372_036_854_775_807,
        10 ** 2_000,
        1,
        1.0,
        1.0e20,
        -0.0,
        "zażółć",
        "a\0b",
        <<255>>,
        {:a, %{"atom" => "b", {1, 2} => []}},
        ~D[2026-08-13],
        ~T[10:11:12.120],
        ~U[2026-08-13 10:11:12Z],
        ~N[2026-08-13 10:11:12],
        &String.upcase/1,
        @missing_struct
      ]

      assert same?(round_trip_through_jsonb(term), term)
    end

    test "a data model keeps its digest" do
      defmodule InlineModelFixture do
        use Hologram.Entity

        attribute :code, :string, format: ~r/^[A-Z]+$/i
        attribute :due_on, :date, default: ~D[2026-08-13]
        attribute :kind, :enum, values: [:big, :small], default: :big
        attribute :ratio, :float, default: 1.0e20
        attribute :starts_at, :datetime, default: ~U[2026-08-13 10:11:12.123456Z]
      end

      entity_types = [Module1, Module13, Module14, Module2, Module52, InlineModelFixture]
      model = Model.from_modules(entity_types, [RoleModule1])

      data_model_digest = Model.digest(model)

      read_model = round_trip_through_jsonb(model)

      assert read_model == model
      assert Model.digest(read_model) == data_model_digest
    end
  end

  describe "encode/1" do
    test "puts the version at the front" do
      assert encode("a") == ~s'[1,"a"]'
    end

    test "tags what JSON has no value for" do
      assert encode(%{a: {1, 1.0}}) ==
               ~s'[1,{"map":[[{"atom":"a"},{"tuple":[1,{"float":"1.0"}]}]]}]'

      assert encode(9_223_372_036_854_775_807) == "[1,9223372036854775807]"

      assert encode(9_223_372_036_854_775_808) ==
               ~s'[1,{"integer":"9223372036854775808"}]'

      assert encode(-9_223_372_036_854_775_808) == "[1,-9223372036854775808]"

      assert encode(-9_223_372_036_854_775_809) ==
               ~s'[1,{"integer":"-9223372036854775809"}]'

      assert encode("a\0") == ~s'[1,{"binary":"YQA="}]'
      assert encode(~D[2026-08-13]) == ~s'[1,{"date":"2026-08-13"}]'
      assert encode(~T[10:11:12]) == ~s'[1,{"time":"10:11:12"}]'
      assert encode(~U[2026-08-13 10:11:12Z]) == ~s'[1,{"datetime":"2026-08-13T10:11:12Z"}]'

      assert encode(~N[2026-08-13 10:11:12]) ==
               ~s'[1,{"naive_datetime":"2026-08-13T10:11:12"}]'

      assert encode(&String.upcase/1) ==
               ~s'[1,{"function":[{"atom":"Elixir.String"},{"atom":"upcase"},1]}]'

      assert encode(%{__struct__: @missing_module, a: 1}) ==
               ~s'[1,{"struct":[{"atom":"Elixir.Hologram.Test.TermCodecMissing"},[[{"atom":"a"},1]]]}]'
    end

    test "gives equal maps the same text, whatever order they were built in" do
      entries = Enum.map(1..1_000, &{"key_#{&1}", &1})
      map = Map.new(entries)

      rebuilt_map =
        entries
        |> Enum.reverse()
        |> Enum.reduce(%{}, fn {key, value}, acc -> Map.put(acc, key, value) end)

      assert encode(rebuilt_map) == encode(map)

      [1, %{"map" => encoded_entries}] =
        map
        |> encode()
        |> Jason.decode!()

      assert encoded_entries == Enum.sort(encoded_entries)
    end

    test "sorts atom keys by their names" do
      assert encode(%{b: 1, a: 2, c: 3}) ==
               ~s'[1,{"map":[[{"atom":"a"},2],[{"atom":"b"},1],[{"atom":"c"},3]]}]'
    end

    test "raises on a pid" do
      pid = self()

      assert_error ArgumentError, "can't encode #{inspect(pid)}", fn -> encode([pid]) end
    end

    test "raises on a port" do
      port = hd(Port.list())

      assert_error ArgumentError, "can't encode #{inspect(port)}", fn -> encode(%{a: port}) end
    end

    test "raises on a reference" do
      reference = make_ref()

      assert_error ArgumentError, "can't encode #{inspect(reference)}", fn ->
        encode({reference})
      end
    end

    test "raises on an anonymous function" do
      function = fn value -> value end

      assert_error ArgumentError, "can't encode #{inspect(function)}", fn -> encode(function) end
    end

    test "raises on a capture of a local function" do
      function = &round_trip/1

      assert_error ArgumentError, "can't encode #{inspect(function)}", fn -> encode(function) end
    end

    test "raises on a bitstring that is not a binary" do
      assert_error ArgumentError, "can't encode <<5::size(3)>>", fn -> encode(<<5::size(3)>>) end
    end

    test "raises on an improper list" do
      assert_error ArgumentError, "can't encode an improper list", fn -> encode([1, 2 | 3]) end
    end
  end
end
