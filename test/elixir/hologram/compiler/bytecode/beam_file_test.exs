defmodule Hologram.Compiler.Bytecode.BeamFileTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Compiler.Bytecode.BeamFile

  alias Hologram.Compiler.Bytecode.BeamFile

  # Fixture modules are compiled from Erlang source and never loaded. merl forms carry no file
  # name, so their lines land in file "" (decoded as []) unless a -file form names one.
  defp compile_erlang(text, opts \\ [], start_line \\ 1) do
    forms = :merl.quote(start_line, String.to_charlist(text))
    {:ok, _module, binary} = :compile.forms(forms, [:binary | opts])

    binary
  end

  defp find_function(beam_file, name, arity) do
    Enum.find(beam_file.functions, &(&1.name == name and &1.arity == arity))
  end

  defp line_chunk(binary) do
    {:ok, {_module, [{~c"Line", line_chunk}]}} = :beam_lib.chunks(binary, [~c"Line"])
    line_chunk
  end

  # The locations of the functions, and the ones of the line instructions in their bodies.
  defp locations(beam_file) do
    function_locations =
      for %{location: {_file, _line} = location} <- beam_file.functions, do: location

    line_locations =
      for {_name, {:line, [{:location, file, line}]}} <- lines(beam_file), do: {file, line}

    {function_locations, line_locations}
  end

  defp lines(beam_file) do
    for function <- beam_file.functions,
        {:line, _location} = instruction <- function.body,
        do: {function.name, instruction}
  end

  # The functions with a nif_start instruction in the BEAM file itself, in BEAM order.
  defp nif_starts(binary) do
    {:beam_file, _module, _exports, _attributes, _compile_info, code} =
      :beam_disasm.file(binary)

    for {:function, name, arity, _entry, instructions} <- code,
        :nif_start in instructions,
        do: {name, arity}
  end

  defp replace_line_chunk(binary, line_chunk) do
    {:ok, _module, chunks} = :beam_lib.all_chunks(binary)

    new_chunks =
      if line_chunk,
        do: List.keyreplace(chunks, ~c"Line", 0, {~c"Line", line_chunk}),
        else: List.keydelete(chunks, ~c"Line", 0)

    {:ok, replaced} = :beam_lib.build_module(new_chunks)

    replaced
  end

  # Loads the binary, gives what the server answers for each item and unloads it.
  defp server_info(binary, module, items) do
    {:module, ^module} = :code.load_binary(module, ~c"nofile", binary)

    try do
      Map.new(items, &{&1, module.module_info(&1)})
    after
      :code.purge(module)
      :code.delete(module)
    end
  end

  @fixture """
  -module(beam_file_fixture).
  -export([sum/1, ok/0, reverse_length/1]).
  sum(X) -> local(X) + lists:sum(X).
  local(X) -> fun(Y) -> Y + X end.
  ok() -> ok.
  reverse_length(X) ->
      Y = lists:reverse(X),
      length(Y).
  """

  describe "literals_with/2" do
    @module_text """
    -module(literals_with_fixture).
    -export([f/0, g/0]).
    f() -> {my_marker, [1, 2]}.
    g() -> {other, "abc"}.
    """

    test "gives only the literals that hold the bytes" do
      binary = compile_erlang(@module_text)

      assert literals_with(binary, "my_marker") == [{:my_marker, [1, 2]}]
      assert literals_with(binary, "no_such_marker") == []
    end

    test "takes a file path" do
      path = :code.which(:re)

      assert is_list(path)
      assert literals_with(path, "no_such_marker") == []
    end

    test "reads compressed literals, and uncompressed ones" do
      binary = compile_erlang(@module_text)
      {:ok, {_module, [{~c"LitT", chunk}]}} = :beam_lib.chunks(binary, [~c"LitT"])

      # Newer OTP versions write the table as it is, after a size of zero.
      table =
        case chunk do
          <<0::32, table::binary>> -> table
          <<_size::32, compressed::binary>> -> :zlib.uncompress(compressed)
        end

      for new_chunk <- [
            <<0::32, table::binary>>,
            <<byte_size(table)::32, :zlib.compress(table)::binary>>
          ] do
        {:ok, _module, chunks} = :beam_lib.all_chunks(binary)

        {:ok, rebuilt} =
          chunks
          |> List.keyreplace(~c"LitT", 0, {~c"LitT", new_chunk})
          |> :beam_lib.build_module()

        assert literals_with(rebuilt, "my_marker") == [{:my_marker, [1, 2]}]
      end
    end

    test "gives none for a module without literals" do
      binary = compile_erlang("-module(no_literals_fixture). -export([f/0]). f() -> ok.")

      assert literals_with(binary, "ok") == []
    end
  end

  describe "read/1" do
    setup do
      [beam_file: read(compile_erlang(@fixture))]
    end

    test "module", %{beam_file: beam_file} do
      assert %BeamFile{module: :beam_file_fixture} = beam_file
    end

    test "attributes, both spellings of behaviour included" do
      source = """
      -module(beam_file_attributes).
      -behaviour(gen_server).
      -behavior(supervisor).
      """

      attributes = read(compile_erlang(source)).attributes

      assert Keyword.take(attributes, [:behavior, :behaviour]) == [
               behavior: [:supervisor],
               behaviour: [:gen_server]
             ]
    end

    test "exports, module_info included", %{beam_file: beam_file} do
      assert beam_file.exports ==
               MapSet.new([
                 {:sum, 1},
                 {:ok, 0},
                 {:reverse_length, 1},
                 {:module_info, 0},
                 {:module_info, 1}
               ])
    end

    test "imports, an external call and arithmetic among them", %{beam_file: beam_file} do
      assert {:lists, :sum, 1} in beam_file.imports
      assert {:erlang, :+, 2} in beam_file.imports
    end

    test "functions in BEAM order, local functions and lambdas included", %{
      beam_file: beam_file
    } do
      assert Enum.map(beam_file.functions, &{&1.name, &1.arity}) == [
               {:sum, 1},
               {:local, 1},
               {:ok, 0},
               {:reverse_length, 1},
               {:module_info, 0},
               {:module_info, 1},
               {:"-local/1-fun-0-", 2}
             ]
    end

    test "exported function", %{beam_file: beam_file} do
      assert find_function(beam_file, :ok, 0) == %{
               name: :ok,
               arity: 0,
               entry: 6,
               fail: 5,
               location: {[], 5},
               body: [{:move, {:atom, :ok}, {:x, 0}}, :return]
             }
    end

    test "local function", %{beam_file: beam_file} do
      assert %{entry: 4, fail: 3, location: {[], 4}} = find_function(beam_file, :local, 1)
    end

    test "lambda", %{beam_file: beam_file} do
      assert find_function(beam_file, :"-local/1-fun-0-", 2) == %{
               name: :"-local/1-fun-0-",
               arity: 2,
               entry: 14,
               fail: 13,
               location: {[], 4},
               body: [{:gc_bif, :+, {:f, 0}, 2, [x: 0, x: 1], {:x, 0}}, :return]
             }
    end

    test "function without a location", %{beam_file: beam_file} do
      assert %{location: nil} = find_function(beam_file, :module_info, 0)
    end

    test "body starts after the entry label", %{beam_file: beam_file} do
      for function <- beam_file.functions do
        refute Enum.any?(function.body, &match?({:label, label} when label == function.entry, &1))
        refute Enum.any?(function.body, &match?({:func_info, _module, _name, _arity}, &1))
      end
    end

    test "body lines are resolved", %{beam_file: beam_file} do
      assert lines(beam_file) == [
               {:reverse_length, {:line, [{:location, [], 7}]}},
               {:reverse_length, {:line, [{:location, [], 8}]}}
             ]
    end

    test "lines across two files" do
      beam_file =
        """
        -module(beam_file_fixture).
        -export([a/1, b/1]).
        a(X) -> lists:reverse(X).
        -file("other.hrl", 1).
        b(X) -> lists:reverse(X).
        """
        |> compile_erlang()
        |> read()

      assert find_function(beam_file, :a, 1).location == {[], 3}
      assert find_function(beam_file, :b, 1).location == {~c"other.hrl", 5}
    end

    test "file index 0 is named after the source's basename" do
      beam_file =
        """
        -module(beam_file_fixture).
        -file("beam_file_fixture.erl", 1).
        -export([a/1]).
        a(X) -> lists:reverse(X).
        """
        |> compile_erlang([{:source, ~c"/a/b/beam_file_fixture.erl"}])
        |> read()

      assert find_function(beam_file, :a, 1).location == {~c"beam_file_fixture.erl", 4}
    end

    test "no_line_info" do
      beam_file = read(compile_erlang(@fixture, [:no_line_info]))

      assert lines(beam_file) == []
      assert Enum.all?(beam_file.functions, &(&1.location == nil))
    end

    test "module without a Line chunk" do
      beam_file =
        @fixture
        |> compile_erlang()
        |> replace_line_chunk(nil)
        |> read()

      assert beam_file.module == :beam_file_fixture
      assert Enum.all?(beam_file.functions, &(&1.location == nil))

      assert lines(beam_file) == [
               {:reverse_length, {:line, []}},
               {:reverse_length, {:line, []}}
             ]
    end

    test "nif_start is dropped in a module that calls load_nif without a -nifs list" do
      binary =
        compile_erlang("""
        -module(beam_file_fixture).
        -export([load/0, ok/0]).
        load() -> erlang:load_nif("path", 0).
        ok() -> ok.
        """)

      # Without this, the test would pass if erlc stopped adding the instruction.
      assert nif_starts(binary) == [load: 0, ok: 0, module_info: 0, module_info: 1]

      beam_file = read(binary)

      refute Enum.any?(beam_file.functions, &(:nif_start in &1.body))
      assert find_function(beam_file, :ok, 0).body == [{:move, {:atom, :ok}, {:x, 0}}, :return]
    end

    test "nif_start is kept in the functions of a -nifs list" do
      beam_file =
        """
        -module(beam_file_fixture).
        -export([declared/0, load/0]).
        -nifs([declared/0]).
        load() -> erlang:load_nif("path", 0).
        declared() -> ok.
        """
        |> compile_erlang()
        |> read()

      assert find_function(beam_file, :declared, 0).body == [
               :nif_start,
               {:move, {:atom, :ok}, {:x, 0}},
               :return
             ]

      for function <- beam_file.functions, function.name != :declared do
        refute :nif_start in function.body
      end
    end

    test "module without records", %{beam_file: beam_file} do
      assert beam_file.records == []
    end

    if String.to_integer(System.otp_release()) >= 29 do
      test "exported and unexported records, in definition order" do
        beam_file =
          """
          -module(beam_file_fixture).
          -export_record([point]).
          -record #point{x = 0, y}.
          -record #empty{}.
          -record #pair{a, b}.
          """
          |> compile_erlang()
          |> read()

        assert beam_file.records == [
                 %{name: :point, exported?: true, fields: [x: {:default, 0}, y: :none]},
                 %{name: :empty, exported?: false, fields: []},
                 %{name: :pair, exported?: false, fields: [a: :none, b: :none]}
               ]
      end

      # Atoms past index 15 take two bytes, integers past one byte a byte count and the bytes,
      # integers past 8 bytes a nested byte count.
      test "defaults held in the Recs chunk" do
        beam_file =
          """
          -module(beam_file_fixture).
          -record #r{a = 7, b = 300, c = -1, d = 100000000000000000000000000000,
                     e = -100000000000000000000000000000, f = foo, g = none, h = [], i,
                     j1, j2, j3, j4, j5, j6, j7, k = bar}.
          """
          |> compile_erlang()
          |> read()

        assert [%{name: :r, fields: fields}] = beam_file.records

        assert fields == [
                 a: {:default, 7},
                 b: {:default, 300},
                 c: {:default, -1},
                 d: {:default, 100_000_000_000_000_000_000_000_000_000},
                 e: {:default, -100_000_000_000_000_000_000_000_000_000},
                 f: {:default, :foo},
                 g: {:default, :none},
                 h: {:default, []},
                 i: :none,
                 j1: :none,
                 j2: :none,
                 j3: :none,
                 j4: :none,
                 j5: :none,
                 j6: :none,
                 j7: :none,
                 k: {:default, :bar}
               ]
      end

      test "defaults held in the literal table" do
        beam_file =
          """
          -module(beam_file_fixture).
          -record #r{a = 1.5, b = {1, 2}, c = <<"bin">>, d = \#{k => 1}, e = "str", f = [1, 2],
                     g = -0.0}.
          """
          |> compile_erlang()
          |> read()

        assert [%{name: :r, fields: fields}] = beam_file.records

        # Strict, so a lost sign on -0.0 fails.
        assert fields === [
                 a: {:default, 1.5},
                 b: {:default, {1, 2}},
                 c: {:default, "bin"},
                 d: {:default, %{k: 1}},
                 e: {:default, ~c"str"},
                 f: {:default, [1, 2]},
                 g: {:default, -0.0}
               ]
      end

      test "default held in a compressed literal table" do
        binary =
          compile_erlang(
            """
            -module(beam_file_fixture).
            -record #r{a = {1, 2}}.
            """,
            [:compressed_literals]
          )

        {:ok, {_module, [{~c"LitT", <<size::32, _rest::binary>>}]}} =
          :beam_lib.chunks(binary, [~c"LitT"])

        assert size > 0

        assert [%{name: :r, fields: [a: {:default, {1, 2}}]}] = read(binary).records
      end
    end

    test "md5" do
      binary = compile_erlang(@fixture)
      {:ok, {:beam_file_fixture, md5}} = :beam_lib.md5(binary)

      assert read(binary).md5 == md5
    end

    test "info, attributes and compile info as the server gives them" do
      binary =
        compile_erlang("""
        -module(beam_file_info_attributes).
        -vsn("1").
        -zebra(1).
        -behaviour(gen_event).
        -apple(2).
        -zebra(3).
        """)

      beam_file = read(binary)
      info = beam_file.info

      assert info.attributes == [
               vsn: ~c"1",
               zebra: [1],
               behaviour: [:gen_event],
               apple: [2],
               zebra: [3]
             ]

      # beam_disasm sorts them.
      assert beam_file.attributes != info.attributes

      assert Keyword.has_key?(info.compile, :version)

      assert Map.take(info, [:attributes, :compile, :md5]) ==
               server_info(binary, :beam_file_info_attributes, [:attributes, :compile, :md5])
    end

    test "info, functions and exports in BEAM order" do
      binary =
        compile_erlang("""
        -module(beam_file_info_functions).
        -export([apple/0, zebra/1]).
        zebra(X) -> local(X).
        local(X) -> fun(Y) -> Y + X end.
        apple() -> ok.
        """)

      info = read(binary).info

      assert info.functions == [
               zebra: 1,
               local: 1,
               apple: 0,
               module_info: 0,
               module_info: 1,
               "-local/1-fun-0-": 2
             ]

      assert info.exports == [zebra: 1, apple: 0, module_info: 0, module_info: 1]

      server = server_info(binary, :beam_file_info_functions, [:exports, :functions])

      assert info.functions == server.functions
      assert Enum.sort(info.exports) == Enum.sort(server.exports)
    end

    test "info, NIFs of a -nifs list" do
      info =
        """
        -module(beam_file_fixture).
        -export([load/0, zebra/0]).
        -nifs([apple/1, zebra/0]).
        zebra() -> apple(1).
        load() -> erlang:load_nif("path", 0).
        apple(_X) -> ok.
        """
        |> compile_erlang()
        |> read()
        |> Map.fetch!(:info)

      assert info.nifs == [zebra: 0, apple: 1]
    end

    test "info, no NIFs in a module that calls load_nif without a -nifs list" do
      info =
        """
        -module(beam_file_fixture).
        -export([load/0]).
        load() -> erlang:load_nif("path", 0).
        """
        |> compile_erlang()
        |> read()
        |> Map.fetch!(:info)

      assert info.nifs == []
    end

    test "info of a stripped BEAM file" do
      {:ok, {:beam_file_fixture, binary}} =
        @fixture
        |> compile_erlang()
        |> :beam_lib.strip()

      info = read(binary).info

      assert info.attributes == []
      assert info.compile == []

      assert Map.take(info, [:attributes, :compile, :md5]) ==
               server_info(binary, :beam_file_fixture, [:attributes, :compile, :md5])
    end

    # Whether the VM's copy of a preloaded module has locations depends on the platform.
    test "preloaded module has locations only when the running VM gives them" do
      {:erlang, binary, _path} = :code.get_object_code(:erlang)
      {function_locations, line_locations} = locations(read(binary))

      [{:erlang, :garbage_collect, _args, info} | _entries] =
        try do
          :erlang.garbage_collect(self(), wrap_term([:abc]))
        rescue
          ArgumentError -> __STACKTRACE__
        end

      if Keyword.has_key?(info, :line) do
        assert function_locations != []
        assert {info[:file], info[:line]} in line_locations
      else
        assert function_locations == []
        assert line_locations == []
      end
    end

    test "module that isn't preloaded keeps its locations" do
      refute :lists in :erlang.pre_loaded()

      {:lists, binary, _path} = :code.get_object_code(:lists)
      {function_locations, line_locations} = locations(read(binary))

      assert [{~c"lists.erl", _line} | _locations] = function_locations
      assert [{~c"lists.erl", _line} | _locations] = line_locations
    end

    test "preloaded module has the running VM's MD5, attributes and compile info" do
      {:zlib, binary, _path} = :code.get_object_code(:zlib)
      beam_file = read(binary)

      assert beam_file.md5 == :zlib.module_info(:md5)
      assert beam_file.info.md5 == :zlib.module_info(:md5)
      assert beam_file.info.attributes == :zlib.module_info(:attributes)
      assert beam_file.info.compile == :zlib.module_info(:compile)
    end

    test "binary that isn't a BEAM file" do
      assert_raise ArgumentError, ~s'invalid BEAM file: {:not_a_beam_file, "abc"}', fn ->
        read("abc")
      end
    end

    # OTP 29's beam_disasm fails on the Line chunk version, OTP 28's leaves it to the reader.
    test "BEAM file with a corrupt chunk" do
      binary =
        @fixture
        |> compile_erlang()
        |> replace_line_chunk(<<1::32, 0::size(4 * 32)>>)

      assert_raise ArgumentError, ~r"^(invalid BEAM file|unsupported Line chunk)", fn ->
        read(binary)
      end
    end
  end

  describe "decode_line_table/2" do
    test "lines across two files" do
      binary =
        compile_erlang("""
        -module(beam_file_fixture).
        -export([a/1, b/1]).
        a(X) -> lists:reverse(X).
        -file("other.hrl", 1).
        b(X) -> lists:reverse(X).
        """)

      assert decode_line_table(line_chunk(binary), []) == {{[], 3}, {~c"other.hrl", 5}}
    end

    # Lines of 16 to 2047 take two bytes, lines of 2048 and more a byte count and the bytes.
    test "lines below and above 2048" do
      binary =
        compile_erlang(
          """
          -module(beam_file_fixture).
          -export([a/1, b/1]).
          a(X) -> lists:reverse(X).







          b(X) -> lists:reverse(X).
          """,
          [],
          2040
        )

      assert decode_line_table(line_chunk(binary), []) == {{[], 2042}, {[], 2050}}
    end

    # Lines of 32768 and more get a leading zero byte, so they don't decode as negative.
    test "line of 32768 or more" do
      binary =
        compile_erlang(
          """
          -module(beam_file_fixture).
          -export([a/1]).
          a(X) -> lists:reverse(X).
          """,
          [],
          40_000
        )

      assert decode_line_table(line_chunk(binary), []) == {{[], 40_002}}
    end

    test "file index 0 is named after the source's basename" do
      text = """
      -module(beam_file_fixture).
      -file("beam_file_fixture.erl", 1).
      -export([a/1]).
      a(X) -> lists:reverse(X).
      """

      source = ~c"/a/b/beam_file_fixture.erl"
      binary = compile_erlang(text, [{:source, source}])

      assert decode_line_table(line_chunk(binary), source: source) ==
               {{~c"beam_file_fixture.erl", 4}}
    end

    test "file index 0 without a source" do
      binary =
        compile_erlang("""
        -module(beam_file_fixture).
        -file("beam_file_fixture.erl", 1).
        -export([a/1]).
        a(X) -> lists:reverse(X).
        """)

      assert decode_line_table(line_chunk(binary), []) == {{[], 4}}
    end

    test "no_line_info" do
      binary = compile_erlang(@fixture, [:no_line_info])

      assert decode_line_table(line_chunk(binary), []) == {}
    end

    test "unsupported version" do
      assert_raise ArgumentError, ~r"^unsupported Line chunk", fn ->
        decode_line_table(<<1::32, 0::size(4 * 32)>>, [])
      end
    end

    test "compact term other than a line or a file switch" do
      assert_raise ArgumentError,
                   "unexpected compact term in the Line chunk: tag 0, value 0",
                   fn ->
                     decode_line_table(<<0::size(3 * 32), 1::32, 0::32, 0>>, [])
                   end
    end
  end

  describe "decode_records/3" do
    @atoms [
      {1, :beam_file_fixture},
      {2, :module_info},
      {3, :erlang},
      {4, :get_module_info},
      {5, :a},
      {6, :b},
      {7, :point},
      {8, true},
      {9, :x},
      {10, :y}
    ]

    test "record with a default and a field without one" do
      chunk = <<0::32, 1::32, 2::32, 5, 114, 130, 23, 64, 146, 1, 162, 0>>

      assert decode_records(chunk, @atoms, {}) == [
               %{name: :point, exported?: true, fields: [x: {:default, 0}, y: :none]}
             ]
    end

    # Integers past 8 bytes: a nested byte count (13 - 9 = 4), then the bytes.
    test "bignum defaults" do
      chunk =
        <<0::32, 1::32, 2::32, 5, 114, 130, 23, 64, 146, 249, 64, 1, 67, 30, 15, 174, 109, 114,
          23, 202, 160, 0, 0, 0, 162, 249, 64, 254, 188, 225, 240, 81, 146, 141, 232, 53, 96, 0,
          0, 0>>

      assert decode_records(chunk, @atoms, {}) == [
               %{
                 name: :point,
                 exported?: true,
                 fields: [
                   x: {:default, 100_000_000_000_000_000_000_000_000_000},
                   y: {:default, -100_000_000_000_000_000_000_000_000_000}
                 ]
               }
             ]
    end

    test "literal default" do
      chunk = <<0::32, 1::32, 1::32, 5, 114, 130, 23, 32, 146, 71, 16>>

      assert decode_records(chunk, @atoms, {:other, 1.5}) == [
               %{name: :point, exported?: true, fields: [x: {:default, 1.5}]}
             ]
    end

    test "unsupported version" do
      assert_raise ArgumentError, "unsupported Recs chunk version 1", fn ->
        decode_records(<<1::32, 0::32, 0::32>>, @atoms, {})
      end
    end

    test "truncated header" do
      assert_raise ArgumentError, "truncated Recs chunk: 8 bytes, the header needs 12", fn ->
        decode_records(<<0::32, 1::32>>, @atoms, {})
      end
    end

    test "record name atom index missing from the atom table" do
      chunk = <<0::32, 1::32, 0::32, 5, 178, 130, 23, 0>>

      assert_raise ArgumentError,
                   "atom index 11 in the Recs chunk is not in the atom table",
                   fn ->
                     decode_records(chunk, @atoms, {})
                   end
    end

    test "default atom index missing from the atom table" do
      chunk = <<0::32, 1::32, 1::32, 5, 114, 130, 23, 32, 146, 178>>

      assert_raise ArgumentError,
                   "atom index 11 in the Recs chunk is not in the atom table",
                   fn ->
                     decode_records(chunk, @atoms, {})
                   end
    end

    test "unexpected default" do
      chunk = <<0::32, 1::32, 1::32, 5, 114, 130, 23, 32, 146, 3>>

      assert_raise ArgumentError,
                   "unexpected compact term in the Recs chunk: tag 3, value 0",
                   fn ->
                     decode_records(chunk, @atoms, {})
                   end
    end

    test "unexpected field list" do
      chunk = <<0::32, 1::32, 0::32, 5, 114, 130, 0>>

      assert_raise ArgumentError,
                   "unexpected compact term in the Recs chunk: tag 0, value 0",
                   fn ->
                     decode_records(chunk, @atoms, {})
                   end
    end

    test "unexpected field list length" do
      chunk = <<0::32, 1::32, 0::32, 5, 114, 130, 23, 3>>

      assert_raise ArgumentError,
                   "unexpected compact term in the Recs chunk: tag 3, value 0",
                   fn ->
                     decode_records(chunk, @atoms, {})
                   end
    end

    test "unexpected literal index" do
      chunk = <<0::32, 1::32, 1::32, 5, 114, 130, 23, 32, 146, 71, 3>>

      assert_raise ArgumentError,
                   "unexpected compact term in the Recs chunk: tag 3, value 0",
                   fn ->
                     decode_records(chunk, @atoms, {1.5})
                   end
    end
  end
end
