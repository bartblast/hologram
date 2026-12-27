defmodule Hologram.Runtime.DeserializerTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Query, only: [put_attribute: 3]
  import Hologram.Runtime.Deserializer

  alias Hologram.Entity.Metadata
  alias Hologram.Runtime.RegexLimitError
  alias Hologram.Runtime.Serializer
  alias Hologram.Test.Fixtures.Policy.Module1

  @delimiter delimiter()

  @regex_bytes_limit_message "the term holds more than the limit of 1000000 bytes of regexes"
  @regex_limit_message "the term holds more than the limit of 500 regexes"

  # Far past anything a node's clock would answer.
  @stamp 4_000_000_000_000_000

  # An entity carrying a recorded change, a trust claim and a stamp, the way a forged one would.
  defp claiming_entity do
    %{priority: 5}
    |> Module1.new()
    |> put_attribute(:priority, 7)
    |> Map.update!(:__meta__, &%{&1 | claim: :trust, stamp: @stamp})
  end

  defp exported_regex(source) do
    %{
      "t" => "t",
      "d" => ["are_exported_pattern", "s", "s#{source}", %{"t" => "l", "d" => ["aexport"]}, "s"]
    }
  end

  defp regex_list(count) do
    %{"t" => "l", "d" => List.duplicate(regex_struct(), count)}
  end

  defp regex_struct(source \\ "ab") do
    %{"t" => "m", "d" => regex_struct_entries("anil", "s#{source}", [])}
  end

  defp regex_struct_entries(client_re_pattern, source_hex, opts_data) do
    [
      ["a__struct__", "aElixir.Regex"],
      ["aopts", %{"t" => "l", "d" => opts_data}],
      ["are_pattern", client_re_pattern],
      ["asource", source_hex]
    ]
  end

  # A name no code holds, so its atom doesn't exist until something creates it.
  defp missing_name(prefix) do
    name = "#{prefix}#{System.unique_integer([:positive])}"

    assert_raise ArgumentError, fn -> String.to_existing_atom(name) end

    name
  end

  test "atoms_whitelist/0 has the atoms of JS interop native values" do
    native_value_atoms = [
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

    assert native_value_atoms -- atoms_whitelist() == []
  end

  describe "deserialize/1, names that don't exist" do
    test "refuses an atom" do
      json = ~s'[4,"a#{missing_name("deserializer_missing_")}"]'

      assert_raise ArgumentError, fn -> deserialize(json) end
    end
  end

  describe "deserialize/1, number of regexes" do
    test "takes as many as the limit" do
      regexes = deserialize([4, regex_list(500)])

      assert length(regexes) == 500
      assert Enum.all?(regexes, &match?(%Regex{source: "ab"}, &1))
    end

    test "refuses one more" do
      assert_error RegexLimitError, @regex_limit_message, fn ->
        deserialize([4, regex_list(501)])
      end
    end

    test "counts the regexes nested in every kind of term together" do
      map = %{"t" => "m", "d" => [["aa", regex_list(125)], [regex_struct(), "i1"]]}
      tuple = %{"t" => "t", "d" => [regex_list(125), "i1"]}
      improper_list = %{"t" => "il", "d" => [regex_list(125), regex_struct()]}

      at_limit = %{"t" => "l", "d" => [map, tuple, improper_list, regex_list(123)]}
      over_limit = %{"t" => "l", "d" => [map, tuple, improper_list, regex_list(124)]}

      assert [%{a: _regexes}, {_more_regexes, 1}, _improper_list, _last_regexes] =
               deserialize([4, at_limit])

      assert_error RegexLimitError, @regex_limit_message, fn -> deserialize([4, over_limit]) end
    end

    test "refuses the regex over the limit before compiling it" do
      # Compiling it would raise a MatchError.
      invalid_regex = %{"t" => "m", "d" => regex_struct_entries("anil", "s(", [])}
      data = %{"t" => "l", "d" => [regex_list(500), invalid_regex]}

      assert_error RegexLimitError, @regex_limit_message, fn -> deserialize([4, data]) end
    end

    test "counts exported regexes" do
      data = %{"t" => "l", "d" => [exported_regex("ab"), regex_list(499)]}
      assert [{:re_exported_pattern, _h, "ab", _o, _c} | _regexes] = deserialize([4, data])

      over_limit = %{"t" => "l", "d" => [exported_regex("ab"), regex_list(500)]}

      assert_error RegexLimitError, @regex_limit_message, fn -> deserialize([4, over_limit]) end
    end

    test "starts over on each call" do
      json = Jason.encode!([4, regex_list(300)])

      assert length(deserialize(json)) == 300
      assert length(deserialize(json)) == 300
    end
  end

  describe "deserialize/1, bytes of regexes" do
    setup do
      # 20,000 bytes, so 50 of them take exactly the limit.
      [regex: regex_struct(String.duplicate("a", 20_000))]
    end

    test "takes as many as the limit", %{regex: regex} do
      regexes = deserialize([4, %{"t" => "l", "d" => List.duplicate(regex, 50)}])

      assert length(regexes) == 50
      assert Enum.all?(regexes, &is_struct(&1, Regex))
    end

    test "refuses one more", %{regex: regex} do
      longer_regex = regex_struct(String.duplicate("a", 20_001))
      data = %{"t" => "l", "d" => [longer_regex | List.duplicate(regex, 49)]}

      error = assert_raise RegexLimitError, fn -> deserialize([4, data]) end

      assert error.message == @regex_bytes_limit_message
      assert error.reason == :too_many_regex_bytes
    end

    test "counts the regexes nested in every kind of term together", %{regex: regex} do
      list = %{"t" => "l", "d" => List.duplicate(regex, 12)}
      map = %{"t" => "m", "d" => [["aa", list], [regex, "i1"]]}
      tuple = %{"t" => "t", "d" => [list, "i1"]}
      improper_list = %{"t" => "il", "d" => [list, regex]}

      at_limit = %{"t" => "l", "d" => [map, tuple, improper_list, list]}
      over_limit = %{"t" => "l", "d" => [map, tuple, improper_list, list, regex_struct("a")]}

      assert [%{a: _regexes}, {_more_regexes, 1}, _improper_list, _last_regexes] =
               deserialize([4, at_limit])

      assert_error RegexLimitError, @regex_bytes_limit_message, fn ->
        deserialize([4, over_limit])
      end
    end

    test "counts exported regexes", %{regex: regex} do
      data = %{"t" => "l", "d" => [exported_regex("a") | List.duplicate(regex, 50)]}

      assert_error RegexLimitError, @regex_bytes_limit_message, fn -> deserialize([4, data]) end
    end

    test "refuses the regex over the limit before compiling it", %{regex: regex} do
      # Compiling it would raise a MatchError.
      regexes = %{"t" => "l", "d" => List.duplicate(regex, 50)}
      data = %{"t" => "l", "d" => [regexes, regex_struct("(")]}

      assert_error RegexLimitError, @regex_bytes_limit_message, fn -> deserialize([4, data]) end
    end

    test "starts over on each call", %{regex: regex} do
      json = Jason.encode!([4, %{"t" => "l", "d" => List.duplicate(regex, 30)}])

      assert length(deserialize(json)) == 30
      assert length(deserialize(json)) == 30
    end
  end

  describe "deserialize_stored/1" do
    test "JSON text spelled the way Postgres spells it" do
      assert deserialize_stored(~s'[4, {"d": [["atitle", "i1"]], "t": "m"}]') == %{title: 1}
    end

    test "atom that doesn't exist yet" do
      name = missing_name("Elixir.Hologram.Test.DeserializerMissing")
      atom = deserialize_stored(~s'[4,"a#{name}"]')

      assert Atom.to_string(atom) == name
    end

    test "struct whose module doesn't exist" do
      name = missing_name("Elixir.Hologram.Test.DeserializerMissing")

      json = ~s'[4,{"t":"m","d":[["a__struct__","a#{name}"],["aa","i1"]]}]'
      term = deserialize_stored(json)

      assert %{__struct__: module, a: 1} = term
      assert map_size(term) == 2
      assert Atom.to_string(module) == name
    end

    test "struct with a field its module no longer has" do
      json = ~s'[4,{"t":"m","d":[["a__struct__","aElixir.Version"],["agone","i1"]]}]'

      assert deserialize_stored(json) == %{__struct__: Version, gone: 1}
    end

    test "Hologram.File struct" do
      json = ~s'[4,{"t":"m","d":[["a__struct__","aElixir.Hologram.File"],["apath","sa.txt"]]}]'

      assert deserialize_stored(json) == %{__struct__: Hologram.File, path: "a.txt"}
    end

    test "improper list" do
      assert [1, 2 | 3]
             |> Serializer.serialize_for_storage!()
             |> deserialize_stored() == [1, 2 | 3]
    end

    test "Hologram.Query struct" do
      query = %Hologram.Query{entity: Module1, trust: true}

      assert [query]
             |> Serializer.serialize_for_storage!()
             |> deserialize_stored() == [query]
    end

    test "Hologram.Template.TrustedHTML struct" do
      html = %Hologram.Template.TrustedHTML{html: "<b>x</b>"}

      assert [html]
             |> Serializer.serialize_for_storage!()
             |> deserialize_stored() == [html]
    end

    test "keeps the claim and the stamp of an entity" do
      entity = claiming_entity()

      assert [entity]
             |> Serializer.serialize_for_storage!()
             |> deserialize_stored() == [entity]
    end

    test "capture of a function of a module that doesn't exist" do
      module_name = missing_name("DeserializerMissing")
      function_name = missing_name("run_")

      capture_name = "#{module_name}#{@delimiter}#{function_name}#{@delimiter}2"

      capture = deserialize_stored(~s'[4,"c#{capture_name}"]')
      info = Function.info(capture)

      assert Atom.to_string(info[:module]) == "Elixir.#{module_name}"
      assert Atom.to_string(info[:name]) == function_name
      assert info[:arity] == 2

      assert deserialize_stored(~s'[4,"c:Elixir.#{capture_name}"]') == capture
    end

    test "regex tuple" do
      json = ~s'[4,{"t":"t","d":["aregex","s@",{"t":"l","d":["acaseless"]}]}]'

      assert deserialize_stored(json) == {:regex, "@", [:caseless]}
    end

    test "has no limit on the number of regexes" do
      regex = %{"t" => "t", "d" => ["aregex", "s@", %{"t" => "l", "d" => []}]}
      json = Jason.encode!([4, %{"t" => "l", "d" => List.duplicate(regex, 501)}])

      assert deserialize_stored(json) == List.duplicate({:regex, "@", []}, 501)
    end

    test "has no limit on the bytes of regexes" do
      source = String.duplicate("a", 1_000_001)
      regex = %{"t" => "t", "d" => ["aregex", "s#{source}", %{"t" => "l", "d" => []}]}

      assert deserialize_stored(Jason.encode!([4, regex])) == {:regex, source, []}
    end

    # Rows hold this text for good, so it must never change, only get a sibling for a newer version.
    test "version 4, every kind of term" do
      items = [
        ~s'"anil"',
        ~s'"atrue"',
        ~s'"atitle"',
        ~s'"aElixir.Calendar.ISO"',
        ~s'"i-12"',
        ~s'"i1180591620717411303424"',
        ~s'"f1.5"',
        ~s'"f1.0e20"',
        ~s'"s"',
        ~s'"szażółć"',
        ~s'"b0610062"',
        ~s'"b0ff"',
        ~s'"b3a0"',
        ~s'"cCalendar.ISO#{@delimiter}parse_date#{@delimiter}2"',
        ~s'"c:Elixir.Calendar.ISO#{@delimiter}parse_date#{@delimiter}2"',
        ~s'"c:lists#{@delimiter}reverse#{@delimiter}1"',
        ~s'{"t":"l","d":[]}',
        ~s'{"t":"t","d":["i1",{"t":"t","d":[]}]}',
        ~s'{"t":"m","d":[["aa","i1"],["sa","i2"]]}',
        ~s'{"t":"m","d":[["a__struct__","aElixir.Date"],["acalendar","aElixir.Calendar.ISO"],' <>
          ~s'["aday","i13"],["amonth","i8"],["ayear","i2026"]]}'
      ]

      json = ~s'[4,{"t":"l","d":[#{Enum.join(items, ",")}]}]'

      assert deserialize_stored(json) === [
               nil,
               true,
               :title,
               Calendar.ISO,
               -12,
               1_180_591_620_717_411_303_424,
               1.5,
               1.0e20,
               "",
               "zażółć",
               "a\0b",
               <<255>>,
               <<5::size(3)>>,
               &Calendar.ISO.parse_date/2,
               &Calendar.ISO.parse_date/2,
               &:lists.reverse/1,
               [],
               {1, {}},
               %{:a => 1, "a" => 2},
               ~D[2026-08-13]
             ]
    end

    test "unknown version" do
      for {version, data} <- [{1, ~s'"__atom__:a"'}, {3, ~s'"aa"'}, {5, ~s'"aa"'}] do
        assert_error ArgumentError,
                     "unknown version #{version} of the stored term format",
                     fn -> deserialize_stored("[#{version},#{data}]") end
      end
    end
  end

  test "max_client_regex_bytes/0" do
    assert max_client_regex_bytes() == 1_000_000
  end

  test "max_client_regexes/0" do
    assert max_client_regexes() == 500
  end

  describe "version 4" do
    test "top-level data, raw JSON" do
      assert deserialize(~s'[4,"axyz"]') == :xyz
    end

    test "top-level data, already JSON-decoded" do
      assert deserialize([4, "axyz"]) == :xyz
    end

    test "atom" do
      assert deserialize(4, "axyz") == :xyz
    end

    test "bitstring, empty" do
      assert deserialize(4, "b") == ""
    end

    test "bitstring, single-byte, without leftover bits" do
      assert deserialize(4, "b0ff") == <<255>>
    end

    test "bitstring, single-byte, with leftover bits" do
      assert deserialize(4, "b3a0") == <<5::size(3)>>
    end

    test "bitstring, multiple-byte, without leftover bits" do
      assert deserialize(4, "b0486f6c6f6772616d") == "Hologram"
    end

    test "bitstring, multiple-byte, with leftover bits" do
      assert deserialize(4, "b3616263a0") == <<97, 98, 99, 5::size(3)>>
    end

    test "float, encoded as float" do
      assert deserialize(4, "f1.23") === 1.23
    end

    test "float, encoded as integer" do
      assert deserialize(4, "f123") === 123.0
    end

    test "float, negative zero" do
      assert deserialize(4, "f-0") === -0.0
    end

    test "Elixir function capture" do
      data = "cCalendar.ISO#{@delimiter}parse_date#{@delimiter}2"

      assert_error Hologram.MisuseError,
                   "a function can't be sent to the server - send an atom instead and choose the function for it in the command",
                   fn -> deserialize(4, data) end
    end

    test "Erlang function capture" do
      data = "c:lists#{@delimiter}reverse#{@delimiter}1"

      assert_error Hologram.MisuseError,
                   "a function can't be sent to the server - send an atom instead and choose the function for it in the command",
                   fn -> deserialize(4, data) end
    end

    test "function capture inside another term" do
      capture = "c:lists#{@delimiter}reverse#{@delimiter}1"
      data = %{"t" => "m", "d" => [["aitems", %{"t" => "l", "d" => ["i1", capture]}]]}

      assert_error Hologram.MisuseError,
                   "a function can't be sent to the server - send an atom instead and choose the function for it in the command",
                   fn -> deserialize(4, data) end
    end

    test "integer" do
      assert deserialize(4, "i123") == 123
    end

    test "list" do
      data = %{"t" => "l", "d" => ["i1", "f2.34"]}
      assert deserialize(4, data) == [1, 2.34]
    end

    test "list, improper" do
      data = %{"t" => "il", "d" => ["i1", "i2"]}
      assert deserialize(4, data) == [1 | 2]
    end

    test "list, improper, with more items" do
      data = %{"t" => "il", "d" => ["i1", "i2", "i3"]}
      assert deserialize(4, data) == [1, 2 | 3]
    end

    test "list, improper, with fewer than 2 items" do
      data = %{"t" => "il", "d" => ["i1"]}

      assert_raise FunctionClauseError, fn ->
        deserialize(4, data)
      end
    end

    test "map" do
      data = %{"t" => "m", "d" => [["ax", "i1"], ["sy", "f2.34"]]}
      assert deserialize(4, data) == %{:x => 1, "y" => 2.34}
    end

    test "map, File.Stream struct" do
      data = %{
        "t" => "m",
        "d" => [["a__struct__", "aElixir.File.Stream"], ["apath", "sa.txt"]]
      }

      assert_error Hologram.MisuseError,
                   "a %File.Stream{} can't be sent to the server - it names something only the server can read, so send the data itself instead",
                   fn -> deserialize(4, data) end
    end

    test "map, Hologram.File struct" do
      data = %{
        "t" => "m",
        "d" => [["a__struct__", "aElixir.Hologram.File"], ["apath", "s/etc/passwd"]]
      }

      assert_error Hologram.MisuseError,
                   "a %Hologram.File{} can't be sent to the server - a dropped file lives only in the browser, so handle the drop in an action",
                   fn -> deserialize(4, data) end
    end

    test "map, Hologram.File struct inside another term" do
      file = %{
        "t" => "m",
        "d" => [["a__struct__", "aElixir.Hologram.File"], ["apath", "s/etc/passwd"]]
      }

      data = %{"t" => "m", "d" => [["afiles", %{"t" => "l", "d" => [file]}]]}

      assert_error Hologram.MisuseError,
                   "a %Hologram.File{} can't be sent to the server - a dropped file lives only in the browser, so handle the drop in an action",
                   fn -> deserialize(4, data) end
    end

    test "map, Hologram.Query struct" do
      data =
        %Hologram.Query{entity: Module1, trust: true}
        |> Serializer.serialize!()
        |> Jason.decode!()
        |> Enum.at(1)

      assert_error Hologram.MisuseError,
                   "a %Hologram.Query{} can't be sent to the server - send the values it is built from and build the query in the command",
                   fn -> deserialize(4, data) end
    end

    test "map, Hologram.Query struct inside an entity in a list" do
      query = %Hologram.Query{entity: Module1, trust: true}

      entity =
        %{priority: 5}
        |> Module1.new()
        |> Map.put(:priority, query)

      json = Serializer.serialize!([entity])

      assert_error Hologram.MisuseError,
                   "a %Hologram.Query{} can't be sent to the server - send the values it is built from and build the query in the command",
                   fn -> deserialize(json) end
    end

    test "map, Hologram.Template.TrustedHTML struct" do
      data =
        %Hologram.Template.TrustedHTML{html: "<b>x</b>"}
        |> Serializer.serialize!()
        |> Jason.decode!()
        |> Enum.at(1)

      assert_error Hologram.MisuseError,
                   "a %Hologram.Template.TrustedHTML{} can't be sent to the server - send the HTML as a string and mark it with trust_html/1 in the command, after sanitizing what users wrote",
                   fn -> deserialize(4, data) end
    end

    test "map, Hologram.Template.TrustedHTML struct inside an entity in a list" do
      html = %Hologram.Template.TrustedHTML{html: "<b>x</b>"}

      entity =
        %{priority: 5}
        |> Module1.new()
        |> Map.put(:priority, html)

      json = Serializer.serialize!([entity])

      assert_error Hologram.MisuseError,
                   "a %Hologram.Template.TrustedHTML{} can't be sent to the server - send the HTML as a string and mark it with trust_html/1 in the command, after sanitizing what users wrote",
                   fn -> deserialize(json) end
    end

    test "map, with a path key" do
      data = %{"t" => "m", "d" => [["apath", "s/etc/passwd"]]}
      assert deserialize(4, data) == %{path: "/etc/passwd"}
    end

    test "map, entity metadata inside an entity in a list, drops the claim and the stamp" do
      entity = claiming_entity()

      assert [result] =
               [entity]
               |> Serializer.serialize!()
               |> deserialize()

      assert result.__meta__ == %Metadata{attribute_ops: %{priority: {:put, 7}}}
      assert %{result | __meta__: entity.__meta__} == entity
    end

    test "pid" do
      data = "pnonode@nohost#{@delimiter}11,222,0"
      assert deserialize(4, data) == pid("0.11.222")
    end

    test "pid of another node" do
      pid = :erlang.binary_to_term(<<131, 88, 119, 6, "a@host", 11::32, 222::32, 3::32>>)

      assert deserialize(4, "pa@host#{@delimiter}11,222,3") == pid
    end

    test "pid with the largest fields" do
      max = 4_294_967_295

      pid =
        :erlang.binary_to_term(<<131, 88, 119, 6, "a@host", max::32, max::32, max::32>>)

      assert deserialize(4, "pa@host#{@delimiter}#{max},#{max},#{max}") == pid
    end

    test "pid with a field that doesn't fit 32 bits" do
      data = "pnonode@nohost#{@delimiter}11,4294967296,0"

      assert_error ArgumentError, "identifier field out of range: 4294967296", fn ->
        deserialize(4, data)
      end
    end

    test "pid with a negative field" do
      data = "pnonode@nohost#{@delimiter}-1,222,0"

      assert_error ArgumentError, "identifier field out of range: -1", fn ->
        deserialize(4, data)
      end
    end

    test "pid of a node whose name is over 255 bytes" do
      node = String.duplicate("ą", 200) <> "@host"

      pid =
        :erlang.binary_to_term(
          <<131, 88, 118, byte_size(node)::16, node::binary, 11::32, 222::32, 7::32>>
        )

      assert deserialize(4, "p#{node}#{@delimiter}11,222,7") == pid
    end

    test "pid with a node name over 255 characters" do
      node = String.duplicate("a", 256)

      assert_raise ArgumentError, fn ->
        deserialize(4, "p#{node}#{@delimiter}11,222,0")
      end
    end

    test "pid with a wrong number of fields" do
      data = "pnonode@nohost#{@delimiter}11,222"

      assert_error ArgumentError, ~s'expected 3 identifier fields, got: "11,222"', fn ->
        deserialize(4, data)
      end
    end

    test "pid in the older form that ends in an origin" do
      data = "pmy_node@my_host#{@delimiter}0,11,222#{@delimiter}server"
      assert deserialize(4, data) == pid("0.11.222")
    end

    test "port" do
      data = "ononode@nohost#{@delimiter}11,0"
      assert deserialize(4, data) == port("0.11")
    end

    test "port of another node with a 64-bit id" do
      port = :erlang.binary_to_term(<<131, 120, 119, 6, "a@host", 5_000_000_000::64, 3::32>>)

      assert deserialize(4, "oa@host#{@delimiter}5000000000,3") == port
    end

    test "port with an id that doesn't fit 64 bits" do
      data = "ononode@nohost#{@delimiter}18446744073709551616,0"

      assert_error ArgumentError, "identifier field out of range: 18446744073709551616", fn ->
        deserialize(4, data)
      end
    end

    test "port with a creation that doesn't fit 32 bits" do
      data = "ononode@nohost#{@delimiter}11,4294967296"

      assert_error ArgumentError, "identifier field out of range: 4294967296", fn ->
        deserialize(4, data)
      end
    end

    test "port of a node whose name is over 255 bytes" do
      node = String.duplicate("ą", 200) <> "@host"

      port =
        :erlang.binary_to_term(
          <<131, 120, 118, byte_size(node)::16, node::binary, 11::64, 7::32>>
        )

      assert deserialize(4, "o#{node}#{@delimiter}11,7") == port
    end

    test "port with a node name over 255 characters" do
      node = String.duplicate("a", 256)

      assert_raise ArgumentError, fn ->
        deserialize(4, "o#{node}#{@delimiter}11,0")
      end
    end

    test "port with a wrong number of fields" do
      data = "ononode@nohost#{@delimiter}11,0,0"

      assert_error ArgumentError, ~s'expected 2 identifier fields, got: "11,0,0"', fn ->
        deserialize(4, data)
      end
    end

    test "port in the older form that ends in an origin" do
      data = "omy_node@my_host#{@delimiter}0,11#{@delimiter}server"
      assert deserialize(4, data) == port("0.11")
    end

    test "reference" do
      data = %{"t" => "r", "n" => "jnonode@nohost", "c" => 0, "i" => [3, 2, 1]}
      assert deserialize(4, data) == ref("0.1.2.3")
    end

    test "reference of a node whose name is over 255 bytes" do
      node = String.duplicate("ą", 200) <> "@host"

      ref =
        :erlang.binary_to_term(
          <<131, 90, 3::16, 118, byte_size(node)::16, node::binary, 7::32, 3::32, 2::32, 1::32>>
        )

      data = %{"t" => "r", "n" => "j#{node}", "c" => 7, "i" => [3, 2, 1]}

      assert deserialize(4, data) == ref
    end

    test "Regex struct" do
      client_ref = %{"t" => "r", "n" => "jhologram_client", "c" => 0, "i" => [3, 2, 1]}
      client_re_pattern = %{"t" => "t", "d" => ["are_pattern", "i0", "i0", "i0", client_ref]}

      data = %{
        "t" => "m",
        "d" => regex_struct_entries(client_re_pattern, "sab", ["acaseless"])
      }

      result = deserialize(4, data)

      assert %Regex{source: "ab", opts: [:caseless]} = result
      assert Regex.match?(result, "AB")
    end

    test "Regex struct with the E modifier" do
      regex = ~r/a(b)/iE

      result =
        regex
        |> Serializer.serialize!()
        |> deserialize()

      assert result == regex
      assert Regex.run(result, "xAB") == ["AB", "B"]
    end

    test "exported regex" do
      {:ok, exported} = :re.compile("(é)$", [:export, :unicode, {:newline, :crlf}])

      result =
        exported
        |> Serializer.serialize!()
        |> deserialize()

      assert result == exported
      assert :re.run("aé\r\n", :re.import(result)) == {:match, [{1, 2}, {1, 2}]}
    end

    test "exported regex without the export option" do
      {:ok, exported} = :re.compile("ab", [:export, :caseless])
      without_option = put_elem(exported, 3, [:caseless])

      result =
        without_option
        |> Serializer.serialize!()
        |> deserialize()

      assert result == without_option
      assert :re.run("xAB", :re.import(result)) == {:match, [{1, 2}]}
    end

    test "exported regex with a code made up by the client" do
      {:ok, exported} = :re.compile("ab", [:export])
      code = "S2RP" <> <<0::800>>
      header = <<"re-PCRE2", :erlang.crc32(code)::32, 1, 0>>

      data = %{
        "t" => "t",
        "d" => [
          "are_exported_pattern",
          "b0" <> Base.encode16(header, case: :lower),
          "sab",
          %{"t" => "l", "d" => ["aexport"]},
          "b0" <> Base.encode16(code, case: :lower)
        ]
      }

      assert deserialize(4, data) == exported

      invalid_data = put_in(data, ["d", Access.at(2)], "s(")
      assert_raise MatchError, fn -> deserialize(4, invalid_data) end
    end

    test "string" do
      assert deserialize(4, "sHologram") == "Hologram"
    end

    test "string, empty" do
      assert deserialize(4, "s") == ""
    end

    test "string, beyond ASCII" do
      assert deserialize(4, "szażółć 🎉") == "zażółć 🎉"
    end

    test "tuple" do
      data = %{"t" => "t", "d" => ["i1", "f2.34"]}
      assert deserialize(4, data) == {1, 2.34}
    end
  end

  if String.to_integer(System.otp_release()) >= 29 do
    describe "version 4, native records" do
      # Field order not alphabetical on purpose: the pairs give the declaration order.
      defp record_data(name, exported?, pairs) do
        %{"t" => "nr", "m" => "anr", "n" => "a#{name}", "e" => "a#{exported?}", "d" => pairs}
      end

      test "exported record, fields in declaration order" do
        data = record_data(:point, true, [["ay", "sb"], ["ax", "i1"]])
        expected = :records.create(:nr, :point, [y: "b", x: 1], %{is_exported: true})

        assert deserialize(4, data) === expected
      end

      test "unexported record" do
        data = record_data(:point, false, [["ax", "i1"], ["ay", "i2"]])
        expected = :records.create(:nr, :point, [x: 1, y: 2], %{is_exported: false})

        assert deserialize(4, data) === expected
      end

      test "empty record" do
        data = record_data(:empty, true, [])
        expected = :records.create(:nr, :empty, [], %{is_exported: true})

        assert deserialize(4, data) === expected
      end

      test "collections as values" do
        data =
          record_data(:point, true, [
            ["ax", %{"t" => "l", "d" => ["i1"]}],
            ["ay", %{"t" => "m", "d" => [["aa", %{"t" => "t", "d" => ["i2"]}]]}]
          ])

        expected = :records.create(:nr, :point, [x: [1], y: %{a: {2}}], %{is_exported: true})

        assert deserialize(4, data) === expected
      end

      test "record in a list" do
        data = %{"t" => "l", "d" => [record_data(:point, true, [["ax", "i1"]])]}
        expected = [:records.create(:nr, :point, [x: 1], %{is_exported: true})]

        assert deserialize(4, data) === expected
      end

      test "record as a map key" do
        data = %{"t" => "m", "d" => [[record_data(:point, true, [["ax", "i1"]]), "sheld"]]}
        expected = %{:records.create(:nr, :point, [x: 1], %{is_exported: true}) => "held"}

        assert deserialize(4, data) === expected
      end

      test "record in a record" do
        data = record_data(:line, true, [["afrom", record_data(:point, true, [["ax", "i1"]])]])
        point = :records.create(:nr, :point, [x: 1], %{is_exported: true})
        expected = :records.create(:nr, :line, [from: point], %{is_exported: true})

        assert deserialize(4, data) === expected
      end

      test "Hologram.Query struct inside a record" do
        query = %Hologram.Query{entity: Module1, trust: true}
        record = :records.create(:nr, :point, [x: query], %{is_exported: true})

        json = Serializer.serialize!(record)

        assert_error Hologram.MisuseError,
                     "a %Hologram.Query{} can't be sent to the server - send the values it is built from and build the query in the command",
                     fn -> deserialize(json) end
      end

      test "refuses a module, name or field that doesn't exist" do
        missing = "a#{missing_name("deserializer_missing_")}"

        module_data = %{record_data(:point, true, [["ax", "i1"]]) | "m" => missing}
        name_data = %{record_data(:point, true, [["ax", "i1"]]) | "n" => missing}
        field_data = record_data(:point, true, [[missing, "i1"]])

        assert_raise ArgumentError, fn -> deserialize(4, module_data) end
        assert_raise ArgumentError, fn -> deserialize(4, name_data) end
        assert_raise ArgumentError, fn -> deserialize(4, field_data) end
      end

      test "refuses a forged duplicate field" do
        data = record_data(:point, true, [["ax", "i1"], ["ax", "i2"]])

        assert_raise ArgumentError, fn -> deserialize(4, data) end
      end

      test "stored record" do
        record = :records.create(:nr, :point, [y: "b", x: 1], %{is_exported: false})

        assert record
               |> Serializer.serialize_for_storage!()
               |> deserialize_stored() === record
      end

      test "stored record whose module doesn't exist yet" do
        name = missing_name("deserializer_missing_")
        json = ~s'[4,{"t":"nr","m":"a#{name}","n":"apoint","e":"atrue","d":[["ax","i1"]]}]'

        record = deserialize_stored(json)
        module = String.to_existing_atom(name)
        expected = :records.create(module, :point, [x: 1], %{is_exported: true})

        assert record === expected
      end
    end
  end

  describe "version 3" do
    test "top-level data, raw JSON" do
      assert deserialize(~s'[3,"axyz"]') == :xyz
    end

    test "top-level data, already JSON-decoded" do
      assert deserialize([3, "axyz"]) == :xyz
    end

    test "atom" do
      assert deserialize(3, "axyz") == :xyz
    end

    test "bitstring, empty" do
      assert deserialize(3, "b") == ""
    end

    test "bitstring, single-byte, without leftover bits" do
      assert deserialize(3, "b061") == "a"
    end

    test "bitstring, single-byte, with leftover bits" do
      assert deserialize(3, "b3a0") == <<5::size(3)>>
    end

    test "bitstring, multiple-byte, without leftover bits" do
      assert deserialize(3, "b0486f6c6f6772616d") == "Hologram"
    end

    test "bitstring, multiple-byte, with leftover bits" do
      assert deserialize(3, "b3616263a0") == <<97, 98, 99, 5::size(3)>>
    end

    test "float, encoded as float" do
      assert deserialize(3, "f1.23") === 1.23
    end

    test "float, encoded as integer" do
      assert deserialize(3, "f123") === 123.0
    end

    test "Elixir function capture" do
      data = "cCalendar.ISO#{@delimiter}parse_date#{@delimiter}2"

      assert_error Hologram.MisuseError,
                   "a function can't be sent to the server - send an atom instead and choose the function for it in the command",
                   fn -> deserialize(3, data) end
    end

    test "Erlang function capture" do
      data = "c:lists#{@delimiter}reverse#{@delimiter}1"

      assert_error Hologram.MisuseError,
                   "a function can't be sent to the server - send an atom instead and choose the function for it in the command",
                   fn -> deserialize(3, data) end
    end

    test "integer" do
      assert deserialize(3, "i123") == 123
    end

    test "list" do
      data = %{"t" => "l", "d" => ["i1", "f2.34"]}
      assert deserialize(3, data) == [1, 2.34]
    end

    test "map" do
      data = %{"t" => "m", "d" => [["ax", "i1"], ["b079", "f2.34"]]}
      assert deserialize(3, data) == %{:x => 1, "y" => 2.34}
    end

    test "pid" do
      data = "pmy_node@my_host#{@delimiter}0,11,222#{@delimiter}server"
      assert deserialize(3, data) == pid("0.11.222")
    end

    test "port" do
      data = "omy_node@my_host#{@delimiter}0,11#{@delimiter}server"
      assert deserialize(3, data) == port("0.11")
    end

    test "reference" do
      data = %{"t" => "r", "n" => "snonode@nohost", "c" => 0, "i" => [3, 2, 1]}
      assert deserialize(3, data) == ref("0.1.2.3")
    end

    test "Regex struct" do
      client_ref = %{"t" => "r", "n" => "shologram_client", "c" => 0, "i" => [3, 2, 1]}
      client_re_pattern = %{"t" => "t", "d" => ["are_pattern", "i0", "i0", "i0", client_ref]}

      data = %{
        "t" => "m",
        "d" => regex_struct_entries(client_re_pattern, "b06162", ["acaseless"])
      }

      result = deserialize(3, data)

      assert %Regex{source: "ab", opts: [:caseless]} = result
      assert Regex.match?(result, "AB")
    end

    test "tuple" do
      data = %{"t" => "t", "d" => ["i1", "f2.34"]}
      assert deserialize(3, data) == {1, 2.34}
    end
  end

  describe "version 2" do
    test "top-level data, raw JSON" do
      assert deserialize(~s'[2,"axyz"]') == :xyz
    end

    test "top-level data, already JSON-decoded" do
      assert deserialize([2, "axyz"]) == :xyz
    end

    test "atom" do
      assert deserialize(2, "axyz") == :xyz
    end

    test "bitstring, empty" do
      assert deserialize(2, "b") == ""
    end

    test "bitstring, single-byte, without leftover bits" do
      assert deserialize(2, "b061") == "a"
    end

    test "bitstring, single-byte, with leftover bits" do
      assert deserialize(2, "b3a0") == <<5::size(3)>>
    end

    test "bitstring, multiple-byte, without leftover bits" do
      assert deserialize(2, "b0486f6c6f6772616d") == "Hologram"
    end

    test "bitstring, multiple-byte, with leftover bits" do
      assert deserialize(2, "b3616263a0") == <<97, 98, 99, 5::size(3)>>
    end

    test "float, encoded as float" do
      assert deserialize(2, "f1.23") === 1.23
    end

    test "float, encoded as integer" do
      assert deserialize(2, "f123") === 123.0
    end

    test "Elixir function capture" do
      data = "cCalendar.ISO#{@delimiter}parse_date#{@delimiter}2"

      assert_error Hologram.MisuseError,
                   "a function can't be sent to the server - send an atom instead and choose the function for it in the command",
                   fn -> deserialize(2, data) end
    end

    test "Erlang function capture" do
      data = "c:lists#{@delimiter}reverse#{@delimiter}1"

      assert_error Hologram.MisuseError,
                   "a function can't be sent to the server - send an atom instead and choose the function for it in the command",
                   fn -> deserialize(2, data) end
    end

    test "integer" do
      assert deserialize(2, "i123") == 123
    end

    test "list" do
      data = %{"t" => "l", "d" => ["i1", "f2.34"]}
      assert deserialize(2, data) == [1, 2.34]
    end

    test "map" do
      data = %{"t" => "m", "d" => [["ax", "i1"], ["b079", "f2.34"]]}
      assert deserialize(2, data) == %{:x => 1, "y" => 2.34}
    end

    test "pid" do
      data = "pmy_node@my_host#{@delimiter}0,11,222#{@delimiter}server"
      assert deserialize(2, data) == pid("0.11.222")
    end

    test "port" do
      data = "omy_node@my_host#{@delimiter}0,11#{@delimiter}server"
      assert deserialize(2, data) == port("0.11")
    end

    test "reference" do
      data = "rmy_node@my_host#{@delimiter}0,1,2,3#{@delimiter}server"
      assert deserialize(2, data) == ref("0.1.2.3")
    end

    test "Regex struct" do
      client_ref = "rmy_node@my_host#{@delimiter}0,1,2,3#{@delimiter}server"
      client_re_pattern = %{"t" => "t", "d" => ["are_pattern", "i0", "i0", "i0", client_ref]}

      data = %{
        "t" => "m",
        "d" => regex_struct_entries(client_re_pattern, "b06162", ["acaseless"])
      }

      result = deserialize(2, data)

      assert %Regex{source: "ab", opts: [:caseless]} = result
      assert Regex.match?(result, "AB")
    end

    test "tuple" do
      data = %{"t" => "t", "d" => ["i1", "f2.34"]}
      assert deserialize(2, data) == {1, 2.34}
    end
  end

  describe "version 1" do
    test "top-level data, raw JSON" do
      assert deserialize(~s'[1,"__atom__:xyz"]') == :xyz
    end

    test "top-level data, already JSON-decoded" do
      assert deserialize([1, "__atom__:xyz"]) == :xyz
    end

    test "atom" do
      assert deserialize(1, "__atom__:xyz") == :xyz
    end

    test "bitstring, binary" do
      assert deserialize(1, "__binary__:a\"bc") == "a\"bc"
    end

    test "bitstring, non-binary" do
      data = %{"type" => "bitstring", "bits" => [1, 0, 1, 0]}
      assert deserialize(1, data) == <<1::1, 0::1, 1::1, 0::1>>
    end

    test "float, encoded as float" do
      assert deserialize(1, "__float__:1.23") === 1.23
    end

    test "float, encoded as integer" do
      assert deserialize(1, "__float__:123") === 123.0
    end

    test "Elixir function capture" do
      data = %{
        "type" => "anonymous_function",
        "capturedModule" => "Calendar.ISO",
        "capturedFunction" => "parse_date",
        "arity" => 2
      }

      assert_error Hologram.MisuseError,
                   "a function can't be sent to the server - send an atom instead and choose the function for it in the command",
                   fn -> deserialize(1, data) end
    end

    test "Erlang function capture" do
      data = %{
        "type" => "anonymous_function",
        "capturedModule" => ":lists",
        "capturedFunction" => "reverse",
        "arity" => 1
      }

      assert_error Hologram.MisuseError,
                   "a function can't be sent to the server - send an atom instead and choose the function for it in the command",
                   fn -> deserialize(1, data) end
    end

    test "integer" do
      assert deserialize(1, "__integer__:123") == 123
    end

    test "list" do
      data = %{
        "type" => "list",
        "data" => ["__integer__:1", "__float__:2.34"]
      }

      assert deserialize(1, data) == [1, 2.34]
    end

    test "map" do
      data = %{
        "type" => "map",
        "data" => [
          ["__atom__:a", "__integer__:1"],
          ["__binary__:b", "__float__:2.34"]
        ]
      }

      assert deserialize(1, data) == %{:a => 1, "b" => 2.34}
    end

    test "map, File.Stream struct" do
      data = %{
        "type" => "map",
        "data" => [
          ["__atom__:__struct__", "__atom__:Elixir.File.Stream"],
          ["__atom__:path", "__binary__:a.txt"]
        ]
      }

      assert_error Hologram.MisuseError,
                   "a %File.Stream{} can't be sent to the server - it names something only the server can read, so send the data itself instead",
                   fn -> deserialize(1, data) end
    end

    test "map, Hologram.File struct" do
      data = %{
        "type" => "map",
        "data" => [
          ["__atom__:__struct__", "__atom__:Elixir.Hologram.File"],
          ["__atom__:path", "__binary__:/etc/passwd"]
        ]
      }

      assert_error Hologram.MisuseError,
                   "a %Hologram.File{} can't be sent to the server - a dropped file lives only in the browser, so handle the drop in an action",
                   fn -> deserialize(1, data) end
    end

    test "map, Hologram.Query struct" do
      data = %{
        "type" => "map",
        "data" => [
          ["__atom__:__struct__", "__atom__:Elixir.Hologram.Query"],
          ["__atom__:trust", "__atom__:true"]
        ]
      }

      assert_error Hologram.MisuseError,
                   "a %Hologram.Query{} can't be sent to the server - send the values it is built from and build the query in the command",
                   fn -> deserialize(1, data) end
    end

    test "map, Hologram.Query struct inside another term" do
      query = %{
        "type" => "map",
        "data" => [
          ["__atom__:__struct__", "__atom__:Elixir.Hologram.Query"],
          ["__atom__:trust", "__atom__:true"]
        ]
      }

      data = %{"type" => "list", "data" => [%{"type" => "tuple", "data" => [query]}]}

      assert_error Hologram.MisuseError,
                   "a %Hologram.Query{} can't be sent to the server - send the values it is built from and build the query in the command",
                   fn -> deserialize(1, data) end
    end

    test "map, Hologram.Template.TrustedHTML struct" do
      data = %{
        "type" => "map",
        "data" => [
          ["__atom__:__struct__", "__atom__:Elixir.Hologram.Template.TrustedHTML"],
          ["__atom__:html", "__binary__:<b>x</b>"]
        ]
      }

      assert_error Hologram.MisuseError,
                   "a %Hologram.Template.TrustedHTML{} can't be sent to the server - send the HTML as a string and mark it with trust_html/1 in the command, after sanitizing what users wrote",
                   fn -> deserialize(1, data) end
    end

    test "map, Hologram.Template.TrustedHTML struct inside another term" do
      html = %{
        "type" => "map",
        "data" => [
          ["__atom__:__struct__", "__atom__:Elixir.Hologram.Template.TrustedHTML"],
          ["__atom__:html", "__binary__:<b>x</b>"]
        ]
      }

      data = %{"type" => "list", "data" => [%{"type" => "tuple", "data" => [html]}]}

      assert_error Hologram.MisuseError,
                   "a %Hologram.Template.TrustedHTML{} can't be sent to the server - send the HTML as a string and mark it with trust_html/1 in the command, after sanitizing what users wrote",
                   fn -> deserialize(1, data) end
    end

    test "map, entity metadata inside an entity in a list, drops the claim and the stamp" do
      metadata = %{
        "type" => "map",
        "data" => [
          ["__atom__:__struct__", "__atom__:Elixir.Hologram.Entity.Metadata"],
          [
            "__atom__:attribute_ops",
            %{
              "type" => "map",
              "data" => [
                [
                  "__atom__:priority",
                  %{"type" => "tuple", "data" => ["__atom__:put", "__integer__:7"]}
                ]
              ]
            }
          ],
          ["__atom__:claim", "__atom__:trust"],
          ["__atom__:relationship_ops", %{"type" => "map", "data" => []}],
          ["__atom__:revisions", %{"type" => "map", "data" => []}],
          ["__atom__:stamp", "__integer__:#{@stamp}"],
          ["__atom__:waiting", %{"type" => "map", "data" => []}]
        ]
      }

      entity = %{
        "type" => "map",
        "data" => [
          ["__atom__:__struct__", "__atom__:Elixir.Hologram.Test.Fixtures.Policy.Module1"],
          ["__atom__:__meta__", metadata],
          ["__atom__:priority", "__integer__:7"]
        ]
      }

      data = %{"type" => "list", "data" => [entity]}

      assert deserialize(1, data) == [
               %{
                 __struct__: Module1,
                 __meta__: %Metadata{attribute_ops: %{priority: {:put, 7}}},
                 priority: 7
               }
             ]
    end

    test "pid" do
      data = %{"type" => "pid", "segments" => [0, 11, 222]}
      assert deserialize(1, data) == pid("0.11.222")
    end

    test "port" do
      data = %{"type" => "port", "value" => "0.11"}
      assert deserialize(1, data) == port("0.11")
    end

    test "reference" do
      data = %{"type" => "reference", "value" => "0.1.2.3"}
      assert deserialize(1, data) == ref("0.1.2.3")
    end

    test "tuple" do
      data = %{
        "type" => "tuple",
        "data" => ["__integer__:1", "__float__:2.34"]
      }

      assert deserialize(1, data) == {1, 2.34}
    end

    test "exported regex" do
      {:ok, exported} = :re.compile("ab", [:export])

      data = %{
        "type" => "tuple",
        "data" => [
          "__atom__:re_exported_pattern",
          "__binary__:header",
          "__binary__:ab",
          %{"type" => "list", "data" => ["__atom__:export"]},
          "__binary__:code"
        ]
      }

      assert deserialize(1, data) == exported
    end
  end
end
