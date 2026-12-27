defmodule Hologram.Runtime.SerializerTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Runtime.Serializer

  alias Hologram.Entity
  alias Hologram.Runtime.Deserializer
  alias Hologram.Test.Fixtures.Entity.Module15

  @delimiter Deserializer.delimiter()

  # A module no code declares.
  @missing_module Hologram.Test.SerializerMissing

  defp left --- right, do: {left, right}

  defp captured_function(value), do: value

  # A map serializes its entries in the order it iterates them, and atom keys iterate in the order
  # of the atom table rather than anything the test controls, so maps are compared with their
  # entries sorted.
  defp decode_sorting_map_entries(json) do
    json
    |> Jason.decode!()
    |> sort_map_entries()
  end

  defp round_trip_through_storage(term) do
    term
    |> serialize_for_storage!()
    |> Deserializer.deserialize_stored()
  end

  # Unlike ===, the external representation tells -0.0 from 0.0 on every OTP release.
  defp same?(term_1, term_2) do
    :erlang.term_to_binary(term_1, [:deterministic, minor_version: 2]) ==
      :erlang.term_to_binary(term_2, [:deterministic, minor_version: 2])
  end

  defp sort_map_entries(%{"t" => "m", "d" => entries} = map) do
    sorted_entries =
      entries
      |> Enum.map(&sort_map_entries/1)
      |> Enum.sort()

    %{map | "d" => sorted_entries}
  end

  defp sort_map_entries(%{"t" => type, "d" => items}) do
    %{"t" => type, "d" => Enum.map(items, &sort_map_entries/1)}
  end

  defp sort_map_entries(items) when is_list(items) do
    Enum.map(items, &sort_map_entries/1)
  end

  defp sort_map_entries(value), do: value

  describe "parse_reference_binary/1" do
    test "NEWER_REFERENCE_EXT with SMALL_ATOM_UTF8_EXT (tag 119)" do
      binary = <<131, 90, 3::16, 119, 13::8, "nonode@nohost", 0::32, 1::32, 2::32, 3::32>>

      assert parse_reference_binary(binary) == {"nonode@nohost", 0, [1, 2, 3]}
    end

    test "the binary a reference serializes to" do
      reference = ref("0.1.2.3")
      binary = :erlang.term_to_binary(reference, minor_version: 2)

      assert parse_reference_binary(binary) == {"nonode@nohost", 0, [3, 2, 1]}
    end

    test "reference of a node whose name is over 255 bytes" do
      node = String.duplicate("ą", 200) <> "@host"

      reference =
        :erlang.binary_to_term(
          <<131, 90, 3::16, 118, byte_size(node)::16, node::binary, 7::32, 1::32, 2::32, 3::32>>
        )

      binary = :erlang.term_to_binary(reference, minor_version: 2)

      assert parse_reference_binary(binary) == {node, 7, [1, 2, 3]}
    end
  end

  describe "pid_fields/1" do
    test "local PID" do
      assert pid_fields(pid("0.11.222")) == [11, 222, 0]
    end

    test "PID of another node" do
      pid =
        :erlang.binary_to_term(<<131, 88, 119, 6, "a@host", 11::32, 222::32, 3_000_000_000::32>>)

      assert pid_fields(pid) == [11, 222, 3_000_000_000]
    end

    test "PID of a node whose name is over 255 bytes" do
      node = String.duplicate("ą", 200) <> "@host"

      pid =
        :erlang.binary_to_term(
          <<131, 88, 118, byte_size(node)::16, node::binary, 11::32, 222::32, 3::32>>
        )

      assert pid_fields(pid) == [11, 222, 3]
    end
  end

  describe "port_fields/1" do
    test "local port" do
      assert port_fields(port("0.11")) == [11, 0]
    end

    test "port of another node with a 64-bit id" do
      port =
        :erlang.binary_to_term(<<131, 120, 119, 6, "a@host", 5_000_000_000::64, 7::32>>)

      assert port_fields(port) == [5_000_000_000, 7]
    end

    test "port of a node whose name is over 255 bytes" do
      node = String.duplicate("ą", 200) <> "@host"

      port =
        :erlang.binary_to_term(
          <<131, 120, 118, byte_size(node)::16, node::binary, 11::64, 7::32>>
        )

      assert port_fields(port) == [11, 7]
    end
  end

  describe "serialize/1" do
    test "a term the format can carry" do
      assert serialize(:abc) == {:ok, ~s'[4,"aabc"]'}
    end

    test "an anonymous function" do
      assert serialize(fn x -> x end) ==
               {:error, "term contains a function that is not a named function capture"}
    end

    test "an improper list" do
      assert serialize([1 | 2]) == {:ok, ~s'[4,{"t":"il","d":["i1","i2"]}]'}
    end
  end

  describe "serialize!/1" do
    test "atom" do
      assert serialize!(:abc) == ~s'[4,"aabc"]'
    end

    test "atom, alias" do
      assert serialize!(Calendar.ISO) == ~s'[4,"aElixir.Calendar.ISO"]'
    end

    test "atom, boolean" do
      assert serialize!(true) == ~s'[4,"atrue"]'
    end

    test "atom, nil" do
      assert serialize!(nil) == ~s'[4,"anil"]'
    end

    test "bitstring, single-byte, without leftover bits" do
      assert serialize!(<<255>>) == ~s'[4,"b0ff"]'
    end

    test "bitstring, single-byte, with leftover bits" do
      assert serialize!(<<5::size(3)>>) == ~s'[4,"b3a0"]'
    end

    test "bitstring, multiple-byte, without leftover bits" do
      assert serialize!(<<255, 254>>) == ~s'[4,"b0fffe"]'
    end

    test "bitstring, multiple-byte, with leftover bits" do
      assert serialize!(<<97, 98, 99, 5::size(3)>>) == ~s'[4,"b3616263a0"]'
    end

    test "bitstring, UTF-8 encoded surrogate" do
      assert serialize!(<<0xED, 0xA0, 0x80>>) == ~s'[4,"b0eda080"]'
    end

    # Read back by the server's own deserializer, the term is the entity as the client may see it.
    test "entity struct, its server-only attribute values replaced by the sentinel" do
      entity = Entity.new(Module15, label: "Report", secret_note: "note_secret", token: "tok_A1")
      serialized = serialize!(entity)

      assert Deserializer.deserialize(serialized) == Entity.strip_server_only(entity)

      refute String.contains?(serialized, "note_secret")
      refute String.contains?(serialized, "tok_A1")
    end

    test "float" do
      assert serialize!(1.23) == ~s'[4,"f1.23"]'
    end

    test "float, negative" do
      assert serialize!(-2.5) == ~s'[4,"f-2.5"]'
    end

    test "float, negative zero" do
      assert serialize!(-0.0) == ~s'[4,"f-0.0"]'
    end

    test "function capture, Elixir module" do
      assert serialize!(&Calendar.ISO.parse_date/2) ==
               ~s'[4,"cCalendar.ISO#{@delimiter}parse_date#{@delimiter}2"]'
    end

    test "function capture, Erlang module" do
      assert serialize!(&:lists.reverse/1) ==
               ~s'[4,"c:lists#{@delimiter}reverse#{@delimiter}1"]'
    end

    test "function capture, local" do
      assert serialize!(&captured_function/1) ==
               ~s'[4,"cHologram.Runtime.SerializerTest#{@delimiter}captured_function#{@delimiter}1"]'
    end

    test "function capture, local, whose name starts with -" do
      assert serialize!(&---/2) ==
               ~s'[4,"cHologram.Runtime.SerializerTest#{@delimiter}---#{@delimiter}2"]'
    end

    test "integer" do
      assert serialize!(123) == ~s'[4,"i123"]'
    end

    test "integer, negative" do
      assert serialize!(-123) == ~s'[4,"i-123"]'
    end

    test "integer, beyond 64 bits" do
      assert serialize!(1_180_591_620_717_411_303_424) == ~s'[4,"i1180591620717411303424"]'
    end

    test "list" do
      assert serialize!([1, :abc]) == ~s'[4,{"t":"l","d":["i1","aabc"]}]'
    end

    test "list, empty" do
      assert serialize!([]) == ~s'[4,{"t":"l","d":[]}]'
    end

    test "list, nested" do
      assert serialize!([1, [2]]) == ~s'[4,{"t":"l","d":["i1",{"t":"l","d":["i2"]}]}]'
    end

    test "list, improper" do
      assert serialize!([1 | 2]) == ~s'[4,{"t":"il","d":["i1","i2"]}]'
    end

    test "list, improper, with more items" do
      assert serialize!([1, 2 | 3]) == ~s'[4,{"t":"il","d":["i1","i2","i3"]}]'
    end

    test "list, improper, with a tuple as its tail" do
      assert serialize!([1 | {2, 3}]) == ~s'[4,{"t":"il","d":["i1",{"t":"t","d":["i2","i3"]}]}]'
    end

    test "list, improper, in a proper list" do
      assert serialize!([[1 | 2], 3]) == ~s'[4,{"t":"l","d":[{"t":"il","d":["i1","i2"]},"i3"]}]'
    end

    test "list, improper, in a map" do
      assert serialize!(%{a: [1 | 2]}) ==
               ~s'[4,{"t":"m","d":[["aa",{"t":"il","d":["i1","i2"]}]]}]'
    end

    test "map" do
      assert serialize!(%{abc: 1}) == ~s'[4,{"t":"m","d":[["aabc","i1"]]}]'
    end

    test "map, empty" do
      assert serialize!(%{}) == ~s'[4,{"t":"m","d":[]}]'
    end

    # An atom key comes before a binary key in a map's own order, so the order is fixed here.
    test "map, multiple entries" do
      assert serialize!(%{:abc => 1, "xyz" => 2.5}) ==
               ~s'[4,{"t":"m","d":[["aabc","i1"],["sxyz","f2.5"]]}]'
    end

    test "pid" do
      assert serialize!(pid("0.11.222")) == ~s'[4,"pnonode@nohost#{@delimiter}11,222,0"]'
    end

    test "pid of another node" do
      pid = :erlang.binary_to_term(<<131, 88, 119, 6, "a@host", 11::32, 222::32, 3::32>>)

      assert serialize!(pid) == ~s'[4,"pa@host#{@delimiter}11,222,3"]'
    end

    test "port" do
      assert serialize!(port("0.11")) == ~s'[4,"ononode@nohost#{@delimiter}11,0"]'
    end

    test "port of another node" do
      port = :erlang.binary_to_term(<<131, 120, 119, 6, "a@host", 11::64, 3::32>>)

      assert serialize!(port) == ~s'[4,"oa@host#{@delimiter}11,3"]'
    end

    test "reference" do
      assert serialize!(ref("0.1.2.3")) ==
               ~s'[4,{"t":"r","n":"jnonode@nohost","c":0,"i":[3,2,1]}]'
    end

    test "Regex struct" do
      regex = ~r/ab/i

      {:re_pattern, capture_count, unicode, crlf, re_pattern_ref} = regex.re_pattern

      {node_str, creation, id_words} =
        re_pattern_ref
        |> :erlang.term_to_binary(minor_version: 2)
        |> parse_reference_binary()

      serialized_re_pattern_ref = %{
        "t" => "r",
        "n" => "j#{node_str}",
        "c" => creation,
        "i" => id_words
      }

      serialized_re_pattern = %{
        "t" => "t",
        "d" => [
          "are_pattern",
          "i#{capture_count}",
          "i#{unicode}",
          "i#{crlf}",
          serialized_re_pattern_ref
        ]
      }

      json = serialize!(regex)

      assert decode_sorting_map_entries(json) == [
               4,
               %{
                 "t" => "m",
                 "d" => [
                   ["a__struct__", "aElixir.Regex"],
                   ["aopts", %{"t" => "l", "d" => ["acaseless"]}],
                   ["are_pattern", serialized_re_pattern],
                   ["asource", "sab"]
                 ],
                 "p" => "ab"
               }
             ]
    end

    test "Regex struct nested in a term" do
      assert %{"d" => [%{"p" => parsed}]} =
               [~r/a(b+)/]
               |> serialize!()
               |> Jason.decode!()
               |> List.last()

      assert parsed == [0, ["a", [26, 1, nil, [2, 1, nil, 0, "b"]]]]
    end

    test "Regex struct whose pattern the parser doesn't handle" do
      assert [4, %{"t" => "m", "d" => entries} = serialized] =
               ~r/a(?C1)b/
               |> serialize!()
               |> Jason.decode!()

      assert ["asource", "sa(?C1)b"] in entries
      refute Map.has_key?(serialized, "p")
    end

    test "Regex struct without its source or options" do
      for key <- [:opts, :source] do
        assert [4, %{"t" => "m", "d" => entries} = serialized] =
                 ~r/ab/
                 |> Map.delete(key)
                 |> serialize!()
                 |> Jason.decode!()

        assert length(entries) == 3
        refute Map.has_key?(serialized, "p")
      end
    end

    test "Regex struct with the E modifier" do
      regex = ~r/ab/iE

      assert [4, %{"t" => "m", "d" => entries} = serialized] =
               regex
               |> serialize!()
               |> Jason.decode!()

      assert [4, serialized_pattern] =
               regex.re_pattern
               |> serialize!()
               |> Jason.decode!()

      refute Map.has_key?(serialized, "p")
      assert ["are_pattern", serialized_pattern] in entries
      assert List.last(serialized_pattern["d"]) == ~s'sS2RP"ab"'
    end

    test "exported regex" do
      {:ok, exported} = :re.compile("ab", [:export])

      # CRC32 of the code, as :erlang.crc32/1 gives it, between the magic bytes and the version
      header = <<"re-PCRE2", :erlang.crc32(~s'S2RP"ab"')::32, 0, 0>>

      assert serialize!(exported) ==
               ~s'[4,{"t":"t","d":["are_exported_pattern",' <>
                 ~s'"b0#{Base.encode16(header, case: :lower)}","sab",' <>
                 ~S'{"t":"l","d":["aexport"]},"sS2RP\"ab\""]}]'
    end

    test "string" do
      assert serialize!("Hologram") == ~s'[4,"sHologram"]'
    end

    test "string, empty" do
      assert serialize!("") == ~s'[4,"s"]'
    end

    test "string, beyond ASCII" do
      assert serialize!("zażółć 🎉") == ~s'[4,"szażółć 🎉"]'
    end

    test "string, characters JSON escapes" do
      assert serialize!(~s'say "hi"\n') == ~S'[4,"ssay \"hi\"\n"]'
    end

    test "struct" do
      json = serialize!(%Version{major: 1, minor: 2, patch: 3, pre: [], build: nil})

      assert decode_sorting_map_entries(json) == [
               4,
               %{
                 "t" => "m",
                 "d" => [
                   ["a__struct__", "aElixir.Version"],
                   ["abuild", "anil"],
                   ["amajor", "i1"],
                   ["aminor", "i2"],
                   ["apatch", "i3"],
                   ["apre", %{"t" => "l", "d" => []}]
                 ]
               }
             ]
    end

    test "tuple" do
      assert serialize!({1, :abc}) == ~s'[4,{"t":"t","d":["i1","aabc"]}]'
    end

    test "tuple, empty" do
      assert serialize!({}) == ~s'[4,{"t":"t","d":[]}]'
    end

    test "reads back as the same term through the server deserializer" do
      term = %{
        bitstrings: [<<255>>, <<5::size(3)>>],
        capture: &Calendar.ISO.parse_date/2,
        identifiers: {pid("0.11.222"), port("0.11"), ref("0.1.2.3")},
        numbers: [1, -2.5, 1_180_591_620_717_411_303_424],
        strings: ["", "Hologram", "zażółć 🎉", ~s'say "hi"\n'],
        values: [:abc, nil, true, {}, [], %{}]
      }

      json = serialize!(term)

      assert Deserializer.deserialize(json) == term
    end

    test "reads back a PID and a port of another node as the same ones" do
      pid = :erlang.binary_to_term(<<131, 88, 119, 6, "a@host", 11::32, 222::32, 3::32>>)
      port = :erlang.binary_to_term(<<131, 120, 119, 6, "a@host", 11::64, 3::32>>)

      json = serialize!({pid, port})

      assert Deserializer.deserialize(json) == {pid, port}
    end

    test "anonymous function" do
      assert_error ArgumentError,
                   "term contains a function that is not a named function capture",
                   fn -> serialize!(fn x -> x end) end
    end
  end

  describe "serialize_for_storage!/1" do
    test "puts the version at the front" do
      assert serialize_for_storage!(:abc) == ~s'[4,"aabc"]'
    end

    test "entity struct, its server-only attribute values kept" do
      entity = Entity.new(Module15, label: "Report", secret_note: "note_secret", token: "tok_A1")

      assert round_trip_through_storage(entity) == entity
    end

    test "string with a NUL" do
      assert serialize_for_storage!("a\0b") == ~s'[4,"b0610062"]'
    end

    test "Regex struct" do
      assert serialize_for_storage!([~r/ab/i]) ==
               ~s'[4,{"t":"l","d":[{"t":"t","d":["aregex","sab",{"t":"l","d":["acaseless"]}]}]}]'
    end

    test "exported regex" do
      {:ok, exported} = :re.compile("ab", [:export])

      assert round_trip_through_storage(exported) == exported
    end

    test "date" do
      json = serialize_for_storage!(~D[2026-08-13])

      assert decode_sorting_map_entries(json) == [
               4,
               %{
                 "t" => "m",
                 "d" => [
                   ["a__struct__", "aElixir.Date"],
                   ["acalendar", "aElixir.Calendar.ISO"],
                   ["aday", "i13"],
                   ["amonth", "i8"],
                   ["ayear", "i2026"]
                 ]
               }
             ]
    end

    test "function capture, its module named the same way whether it exists or not" do
      assert serialize_for_storage!(&Calendar.ISO.parse_date/2) ==
               ~s'[4,"c:Elixir.Calendar.ISO#{@delimiter}parse_date#{@delimiter}2"]'

      assert serialize_for_storage!(Function.capture(@missing_module, :run, 2)) ==
               ~s'[4,"c:Elixir.Hologram.Test.SerializerMissing#{@delimiter}run#{@delimiter}2"]'
    end

    test "terms that can't be stored" do
      for term <- [
            self(),
            hd(Port.list()),
            make_ref(),
            fn value -> value end,
            &captured_function/1,
            :"a\0b",
            Function.capture(:"a\0b", :run, 1),
            Function.capture(:lists, :"a\0b", 1),
            Function.capture(:"a\x7Fb", :run, 1),
            Function.capture(:lists, :"a\x7Fb", 1)
          ],
          nesting_term <- [term, %{a: [{term}]}, %{term => 1}] do
        assert_error ArgumentError, "can't encode #{inspect(term)}", fn ->
          serialize_for_storage!(nesting_term)
        end
      end
    end

    test "improper list" do
      assert serialize_for_storage!([1, 2 | 3]) == ~s'[4,{"t":"il","d":["i1","i2","i3"]}]'
    end

    test "improper list with a tail that can't be stored" do
      term = self()

      assert_error ArgumentError, "can't encode #{inspect(term)}", fn ->
        serialize_for_storage!([1 | term])
      end
    end
  end

  describe "serialize_for_storage!/1, read back through the server deserializer" do
    test "atoms" do
      term = [nil, true, false, :title, :"with space", :"", :zażółć, Module15, @missing_module]

      assert round_trip_through_storage(term) === term
    end

    test "numbers" do
      integers = [0, -1, 9_223_372_036_854_775_808, 10 ** 2_000, -(10 ** 2_000)]
      floats = [0.0, -0.0, 1.0, -2.5, 0.1, 1.0e20, 1.0e-7, 1.0e308, 5.0e-324]
      term = integers ++ floats

      assert same?(round_trip_through_storage(term), term)
    end

    test "strings and bitstrings" do
      strings = ["", "zażółć 🚀", ~s'"quoted" \\ back', "a\nb\t\e", "\u2028", @delimiter]

      bitstrings = [
        "a\0b",
        <<0>>,
        <<255, 254>>,
        "abc" <> <<0xC3>>,
        <<0xED, 0xA0, 0x80>>,
        <<5::size(3)>>
      ]

      term = strings ++ bitstrings

      assert round_trip_through_storage(term) === term
    end

    test "lists and tuples" do
      term = [[], [title: "x", done: false], ~c"abc", [[], [[]]], {}, {:a, "b", {1.5, nil}}]

      assert round_trip_through_storage(term) === term
    end

    test "maps" do
      term = [
        %{},
        %{a: 1, b: %{c: [2]}},
        %{"a" => 1, :a => 2},
        %{{1, 2} => %{[] => nil}},
        %{1 => :integer, 1.0 => :float}
      ]

      assert round_trip_through_storage(term) === term
    end

    test "dates and times" do
      term = [
        ~D[0000-01-01],
        ~D[-0044-03-15],
        Date.new!(10_000, 1, 1),
        %{~D[2026-08-13] | calendar: Hologram.Test.OtherCalendar},
        ~T[10:11:12],
        ~T[10:11:12.120],
        %{~T[10:11:12] | microsecond: {123_456, 3}},
        ~N[2026-08-13 10:11:12.120],
        ~U[2026-08-13 10:11:12.123456Z],
        %{
          ~U[2026-08-13 10:11:12Z]
          | std_offset: 3_600,
            time_zone: "Europe/Warsaw",
            utc_offset: 3_600,
            zone_abbr: "CEST"
        }
      ]

      assert round_trip_through_storage(term) === term
    end

    test "structs" do
      term = [
        1..10//3,
        MapSet.new([1, :a]),
        URI.parse("https://hologram.page"),
        %{__struct__: @missing_module, b: [1.0], a: {:x, "y"}},
        %{__struct__: "Task"}
      ]

      assert round_trip_through_storage(term) === term
    end

    test "function captures" do
      term = [
        &String.upcase/1,
        &:lists.sort/1,
        Function.capture(@missing_module, :run?, 0),
        Function.capture(nil, :run, 0)
      ]

      assert round_trip_through_storage(term) === term
    end

    test "Regex struct, as the tuple the data model keeps of one" do
      op = %{op: :add_attribute, opts: [format: ~r/^a\.b$/i]}

      assert round_trip_through_storage(op) === %{
               op: :add_attribute,
               opts: [format: {:regex, "^a\\.b$", [:caseless]}]
             }
    end

    test "data that looks like the format's own" do
      term = [
        "aabc",
        "b0ff",
        "i1",
        "sabc",
        :aabc,
        %{"t" => "m", "d" => []},
        %{"t" => "l", "d" => ["i1"]},
        [4, "aabc"],
        {:regex, "@", []}
      ]

      assert round_trip_through_storage(term) === term
    end
  end

  # OTP 28 has no native records.
  if String.to_integer(System.otp_release()) >= 29 do
    describe "native records" do
      # Field order not alphabetical on purpose: the pairs keep the declaration order.
      defp point(exported? \\ true) do
        :records.create(:nr, :point, [y: "b", x: 1], %{is_exported: exported?})
      end

      @point_json ~s'{"t":"nr","m":"anr","n":"apoint","e":"atrue","d":[["ay","sb"],["ax","i1"]]}'

      test "exported record, fields in declaration order" do
        assert serialize!(point()) == ~s'[4,#{@point_json}]'
      end

      test "unexported record" do
        assert serialize!(point(false)) ==
                 ~s'[4,{"t":"nr","m":"anr","n":"apoint","e":"afalse","d":[["ay","sb"],["ax","i1"]]}]'
      end

      test "empty record" do
        record = :records.create(:nr, :empty, [], %{is_exported: true})

        assert serialize!(record) ==
                 ~s'[4,{"t":"nr","m":"anr","n":"aempty","e":"atrue","d":[]}]'
      end

      test "module that is an Elixir alias" do
        record =
          :records.create(Hologram.Test.SerializerRecord, :point, [x: 1], %{is_exported: true})

        assert serialize!(record) ==
                 ~s'[4,{"t":"nr","m":"aElixir.Hologram.Test.SerializerRecord","n":"apoint","e":"atrue","d":[["ax","i1"]]}]'
      end

      test "record nested in a list, a tuple and a map value" do
        assert serialize!([{%{a: point()}}]) ==
                 ~s'[4,{"t":"l","d":[{"t":"t","d":[{"t":"m","d":[["aa",#{@point_json}]]}]}]}]'
      end

      test "record as a map key" do
        assert serialize!(%{point() => 1}) == ~s'[4,{"t":"m","d":[[#{@point_json},"i1"]]}]'
      end

      test "record holding a record and collections" do
        record =
          :records.create(:nr, :line, [from: point(), via: [{1}]], %{is_exported: true})

        assert serialize!(record) ==
                 ~s'[4,{"t":"nr","m":"anr","n":"aline","e":"atrue","d":[["afrom",#{@point_json}],["avia",{"t":"l","d":[{"t":"t","d":["i1"]}]}]]}]'
      end

      test "record holding an anonymous function" do
        record = :records.create(:nr, :handler, [run: fn x -> x end], %{is_exported: true})

        assert serialize(record) ==
                 {:error, "term contains a function that is not a named function capture"}
      end

      test "storage target writes the same form" do
        assert serialize_for_storage!(point()) == ~s'[4,#{@point_json}]'
      end

      test "storage target, record holding a pid" do
        term = self()
        record = :records.create(:nr, :owner, [pid: term], %{is_exported: true})

        assert_error ArgumentError, "can't encode #{inspect(term)}", fn ->
          serialize_for_storage!(record)
        end
      end

      test "storage target, record whose field name has a NUL" do
        record = :records.create(:nr, :point, [{:"a\0b", 1}], %{is_exported: true})

        assert_error ArgumentError, "can't encode #{inspect(:"a\0b")}", fn ->
          serialize_for_storage!(record)
        end
      end
    end
  end
end
