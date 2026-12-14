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

  defp lines(beam_file) do
    for function <- beam_file.functions,
        {:line, _location} = instruction <- function.body,
        do: {function.name, instruction}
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

  describe "read/1" do
    setup do
      [beam_file: read(compile_erlang(@fixture))]
    end

    test "module", %{beam_file: beam_file} do
      assert %BeamFile{module: :beam_file_fixture} = beam_file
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

    test "compact term with a nested length" do
      assert_raise ArgumentError, ~r"nested length", fn ->
        decode_line_table(<<0::size(3 * 32), 1::32, 0::32, 0xF9>>, [])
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
end
