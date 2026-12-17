defmodule Hologram.Compiler.Bytecode.Instructions.BinariesTest do
  use Hologram.Test.BasicCase, async: true
  import Bitwise
  import Hologram.Test.BytecodeRunner

  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Instructions.Binaries
  alias Hologram.Compiler.Bytecode.Instructions.Calls
  alias Hologram.Compiler.Bytecode.Instructions.Collections
  alias Hologram.Compiler.Bytecode.Instructions.Moves

  @families [Moves, Calls, Collections, Binaries]

  defp beam_file(module, functions) do
    %BeamFile{
      module: module,
      exports: MapSet.new(functions, &{&1.name, &1.arity}),
      functions: functions
    }
  end

  # f/arity with entry label 2, fail label 1 and a local label 3 at the end.
  defp function(body, arity, location) do
    %{
      name: :f,
      arity: arity,
      entry: 2,
      fail: 1,
      location: location,
      body: body ++ [{:label, 3}, :return]
    }
  end

  defp compile(body, arity \\ 1, location \\ nil) do
    :m
    |> beam_file([function(body, arity, location)])
    |> Bytecode.compile(@families)
  end

  defp create_bin(fail, segments),
    do: {:bs_create_bin, fail, 0, 2, 1, {:x, 0}, {:list, List.flatten(segments)}}

  defp assert_keys(binary, keys) do
    used = instruction_keys(binary)
    assert Enum.all?(keys, &(&1 in used)), "#{inspect(keys)} not all in #{inspect(used)}"
  end

  defp assert_segment_types(binary, types) do
    used = segment_types(BeamFile.read(binary).functions)
    assert Enum.all?(types, &(&1 in used)), "#{inspect(types)} not all in #{inspect(used)}"
  end

  defp segment_types(functions) do
    for function <- functions,
        {:bs_create_bin, _fail, _alloc, _live, _unit, _dst, {:list, items}} <- function.body,
        [{:atom, type} | _rest] <- Enum.chunk_every(items, 6),
        into: MapSet.new(),
        do: type
  end

  defp assert_start_match4_modes(binary, modes) do
    used =
      for function <- BeamFile.read(binary).functions,
          {:bs_start_match4, {:atom, mode}, _live, _src, _dst} <- function.body,
          into: MapSet.new(),
          do: mode

    assert Enum.all?(modes, &(&1 in used)), "#{inspect(modes)} not all in #{inspect(used)}"
  end

  # An integer command is given as {:integer, sorted flags}, any other one by its name.
  defp assert_match_commands(binary, commands) do
    used =
      for function <- BeamFile.read(binary).functions,
          {:bs_match, _fail, _match_context, {:commands, function_commands}} <- function.body,
          command <- function_commands,
          into: MapSet.new(),
          do: match_command(command)

    assert Enum.all?(commands, &(&1 in used)), "#{inspect(commands)} not all in #{inspect(used)}"
  end

  defp match_command({:integer, _live, {:literal, flags}, _size, _unit, _dst}),
    do: {:integer, Enum.sort(flags)}

  defp match_command(command), do: elem(command, 0)

  defp bs_match(fail, commands), do: {:bs_match, fail, {:x, 1}, {:commands, commands}}

  describe "encoding" do
    test "bs_init_writable" do
      assert compile([:bs_init_writable]) =~ ~s/\nx0 = Type.bitstring("");\n/
    end

    test "bs_create_bin with a literal size and a register size" do
      js =
        compile(
          [
            create_bin({:f, 0}, [
              [{:atom, :integer}, 1, 1, nil, {:x, 0}, {:integer, 8}],
              [{:atom, :float}, 2, 1, nil, {:tr, {:x, 1}, :any}, {:tr, {:x, 0}, :any}]
            ])
          ],
          2
        )

      assert js =~ "\nconst c0 = Type.integer(8n);\n"

      assert js =~
               ~s/\nx0 = Bitstring.build([["integer", 1, 1, false, x0, c0], / <>
                 ~s/["float", 2, 1, false, x1, x0]]);\n/
    end

    test "bs_create_bin with size all and undefined passes a null size" do
      js =
        compile([
          create_bin({:f, 0}, [
            [{:atom, :binary}, 1, 8, nil, {:x, 0}, {:atom, :all}],
            [{:atom, :utf8}, 2, 0, nil, {:x, 0}, {:atom, :undefined}]
          ])
        ])

      assert js =~
               ~s/\nx0 = Bitstring.build([["binary", 1, 8, false, x0, null], / <>
                 ~s/["utf8", 2, 0, false, x0, null]]);\n/
    end

    test "bs_create_bin with a string segment interns the string" do
      js =
        compile([
          create_bin({:f, 0}, [
            [{:atom, :string}, 0, 8, nil, {:string, "abc"}, {:integer, 3}]
          ])
        ])

      assert js =~ ~s/\nconst c0 = Type.bitstring("abc");\n/
      assert js =~ ~s/\nx0 = Bitstring.build([["string", 0, 8, false, c0, null]]);\n/
    end

    test "bs_create_bin with a literal value interns it" do
      js =
        compile([
          create_bin({:f, 0}, [[{:atom, :integer}, 0, 1, nil, {:integer, 1}, {:integer, 3}]])
        ])

      assert js =~ ~s/\nx0 = Bitstring.build([["integer", 0, 1, false, c0, c1]]);\n/
    end

    test "bs_create_bin with little, native and other flags" do
      js =
        compile([
          create_bin({:f, 0}, [
            [{:atom, :integer}, 1, 1, {:literal, [:little]}, {:x, 0}, {:integer, 8}],
            [{:atom, :integer}, 2, 1, {:literal, [:native, :signed]}, {:x, 0}, {:integer, 8}],
            [{:atom, :integer}, 3, 1, {:literal, [:big, :unsigned]}, {:x, 0}, {:integer, 8}],
            [{:atom, :integer}, 4, 1, {:literal, [{:anno, []}]}, {:x, 0}, {:integer, 8}]
          ])
        ])

      assert js =~
               ~s/Bitstring.build([["integer", 1, 1, true, x0, c0], / <>
                 ~s/["integer", 2, 1, true, x0, c0], ["integer", 3, 1, false, x0, c0], / <>
                 ~s/["integer", 4, 1, false, x0, c0]]);/
    end

    test "bs_create_bin with append and private_append segments" do
      for type <- [:append, :private_append] do
        js =
          compile(
            [
              create_bin({:f, 0}, [
                [{:atom, type}, 1, 8, nil, {:tr, {:x, 1}, :any}, {:atom, :all}],
                [{:atom, :integer}, 2, 1, nil, {:x, 0}, {:integer, 8}]
              ])
            ],
            2
          )

        assert js =~
                 ~s/\nx0 = Bitstring.build([["append", 1, 8, false, x1, null], / <>
                   ~s/["integer", 2, 1, false, x0, c0]]);\n/
      end
    end

    test "bs_create_bin in a body writes the location first" do
      body = [create_bin({:f, 0}, [[{:atom, :integer}, 1, 1, nil, {:x, 0}, {:integer, 8}]])]

      assert compile(body, 1, {~c"m.erl", 7}) =~
               ~s/\nInterpreter.setFrameLocation("m.erl", 7);\n/ <>
                 ~s/x0 = Bitstring.build([["integer", 1, 1, false, x0, c0]]);\n/
    end

    test "bs_create_bin with a fail label jumps on a boxed error" do
      body = [create_bin({:f, 3}, [[{:atom, :integer}, 1, 1, nil, {:x, 0}, {:integer, 8}]])]

      assert compile(body, 1, {~c"m.erl", 7}) =~
               ~s/case 2:\ntry { x0 = Bitstring.build([["integer", 1, 1, false, x0, c0]]); } / <>
                 "catch (error) { if (!(error instanceof HologramBoxedError)) throw error; " <>
                 "{label = 3; continue body;} }\n"
    end

    test "bs_create_bin with a fail label at the func_info label raises function_clause" do
      body = [create_bin({:f, 1}, [[{:atom, :integer}, 1, 1, nil, {:x, 0}, {:integer, 8}]])]

      assert compile(body) =~
               ~s/try { x0 = Bitstring.build([["integer", 1, 1, false, x0, c0]]); } / <>
                 "catch (error) { if (!(error instanceof HologramBoxedError)) throw error; " <>
                 ~s/return Interpreter.raiseFunctionClause("m", "f", [x0], null, null); }\n/
    end

    test "bs_start_match3 with a local fail label" do
      assert compile([{:test, :bs_start_match3, {:f, 3}, 1, [x: 0], {:x, 1}}]) =~
               "\n{const c = Bitstring.startMatch(x0); " <>
                 "if (c === null) {label = 3; continue body;} x1 = c;}\n"
    end

    test "bs_start_match3 failing to the func_info label writes Dst only on success" do
      assert compile([{:test, :bs_start_match3, {:f, 1}, 1, [x: 0], {:x, 0}}]) =~
               "\n{const c = Bitstring.startMatch(x0); " <>
                 ~s/if (c === null) return Interpreter.raiseFunctionClause("m", "f", [x0], null, null); / <>
                 "x0 = c;}\n"
    end

    test "bs_start_match4 with no_fail and resume" do
      for mode <- [:no_fail, :resume] do
        body = [{:bs_start_match4, {:atom, mode}, 1, {:tr, {:x, 0}, :any}, {:y, 0}}]
        assert compile(body) =~ "\ny0 = Bitstring.startMatch(x0);\n"
      end
    end

    test "bs_start_match4 with a fail label" do
      assert compile([{:bs_start_match4, {:f, 3}, 1, {:x, 0}, {:x, 0}}]) =~
               "\n{const c = Bitstring.startMatch(x0); " <>
                 "if (c === null) {label = 3; continue body;} x0 = c;}\n"
    end

    test "bs_start_match3 without a fail label raises CompileError" do
      instruction = {:test, :bs_start_match3, {:f, 0}, 1, [x: 0], {:x, 1}}

      assert_raise Hologram.CompileError,
                   "the bytecode compiler can't compile #{inspect(instruction)}, in :m.f/1",
                   fn -> compile([instruction]) end
    end

    test "bs_start_match4 without a fail label raises CompileError" do
      instruction = {:bs_start_match4, {:f, 0}, 1, {:x, 0}, {:x, 1}}

      assert_raise Hologram.CompileError,
                   "the bytecode compiler can't compile #{inspect(instruction)}, in :m.f/1",
                   fn -> compile([instruction]) end
    end

    test "bs_get_position and bs_set_position" do
      js =
        compile([
          {:bs_get_position, {:x, 0}, {:y, 0}, 1},
          {:bs_get_position, {:tr, {:y, 1}, :any}, {:x, 1}, 1},
          {:bs_set_position, {:tr, {:x, 0}, :any}, {:y, 0}},
          {:bs_set_position, {:y, 1}, {:x, 1}}
        ])

      assert js =~
               "\ny0 = x0.offset;\nx1 = y1.offset;\nx0.offset = y0;\ny1.offset = x1;\n"
    end

    test "bs_set_position with a literal position raises CompileError" do
      assert_raise Hologram.CompileError,
                   "the bytecode compiler can't compile " <>
                     "{:bs_set_position, {:x, 0}, {:integer, 0}}, in :m.f/1",
                   fn -> compile([{:bs_set_position, {:x, 0}, {:integer, 0}}]) end
    end

    test "bs_get_tail" do
      assert compile([{:bs_get_tail, {:tr, {:x, 0}, :any}, {:y, 0}, 1}]) =~
               "\ny0 = Bitstring.matchTail(x0);\n"
    end

    test "bs_match with ensure_at_least unit 1 and integer, binary, skip and get_tail" do
      js =
        compile(
          [
            bs_match({:f, 3}, [
              {:ensure_at_least, 24, 1},
              {:integer, 2, {:literal, []}, 3, 1, {:x, 0}},
              {:binary, 2, {:literal, []}, 2, 8, {:tr, {:x, 2}, :any}},
              {:skip, 5},
              {:get_tail, 3, 1, {:x, 1}}
            ])
          ],
          2
        )

      assert js =~
               "\nif (x1.bitCount - x1.offset < 24) {label = 3; continue body;}\n" <>
                 "x0 = Bitstring.matchInteger(x1, 3, false, false);\n" <>
                 "x2 = Bitstring.matchBitstring(x1, 16);\n" <>
                 "x1.offset += 5;\n" <>
                 "x1 = Bitstring.matchTail(x1);\n"
    end

    test "bs_match with ensure_at_least unit 8 and ensure_exactly" do
      js =
        compile(
          [bs_match({:f, 3}, [{:ensure_at_least, 8, 8}, {:skip, 8}, {:ensure_exactly, 16}])],
          2
        )

      assert js =~
               "\n{const r = x1.bitCount - x1.offset - 8; " <>
                 "if (r < 0 || r % 8 !== 0) {label = 3; continue body;}}\n" <>
                 "x1.offset += 8;\n" <>
                 "if (x1.bitCount - x1.offset !== 16) {label = 3; continue body;}\n"
    end

    test "bs_match integer flags" do
      js =
        compile(
          [
            bs_match({:f, 3}, [
              {:ensure_at_least, 48, 1},
              {:integer, 2, {:literal, [:little]}, 16, 1, {:x, 0}},
              {:integer, 2, {:literal, [:native]}, 8, 1, {:x, 0}},
              {:integer, 2, {:literal, [:signed]}, 16, 1, {:x, 0}},
              {:integer, 2, {:literal, [:signed, :little]}, 1, 8, {:x, 0}}
            ])
          ],
          2
        )

      assert js =~
               "\nx0 = Bitstring.matchInteger(x1, 16, false, true);\n" <>
                 "x0 = Bitstring.matchInteger(x1, 8, false, true);\n" <>
                 "x0 = Bitstring.matchInteger(x1, 16, true, false);\n" <>
                 "x0 = Bitstring.matchInteger(x1, 8, true, true);\n"
    end

    test "bs_match with =:=" do
      js =
        compile(
          [bs_match({:f, 3}, [{:ensure_at_least, 31, 1}, {:"=:=", nil, 31, 1_633_837_924}])],
          2
        )

      assert js =~
               "\nif (!Bitstring.matchEquals(x1, 31, 1633837924)) {label = 3; continue body;}\n"
    end

    test "bs_match failing to the func_info label raises FunctionClauseError" do
      js = compile([bs_match({:f, 1}, [{:ensure_exactly, 8}, {:"=:=", nil, 8, 1}])], 2)

      raise_js = ~s/return Interpreter.raiseFunctionClause("m", "f", [x0, x1], null, null);/

      assert js =~
               "\nif (x1.bitCount - x1.offset !== 8) #{raise_js}\n" <>
                 "if (!Bitstring.matchEquals(x1, 8, 1)) #{raise_js}\n"
    end

    test "bs_match with =:= over 31 bits raises CompileError" do
      instruction = bs_match({:f, 3}, [{:ensure_at_least, 32, 1}, {:"=:=", nil, 32, 1}])

      assert_raise Hologram.CompileError,
                   "the bytecode compiler can't compile #{inspect(instruction)}, in :m.f/2",
                   fn -> compile([instruction], 2) end
    end

    test "bs_match without a fail label raises CompileError" do
      instruction = bs_match({:f, 0}, [{:ensure_at_least, 8, 1}, {:skip, 8}])

      assert_raise Hologram.CompileError,
                   "the bytecode compiler can't compile #{inspect(instruction)}, in :m.f/2",
                   fn -> compile([instruction], 2) end
    end

    test "byte_size and bit_size give a match context's remaining size" do
      for {name, method} <- [byte_size: "matchContextByteSize", bit_size: "matchContextBitSize"] do
        js =
          compile(
            [{:gc_bif, name, {:f, 0}, 2, [{:tr, {:x, 0}, :any}], {:x, 1}}],
            1,
            {~c"m.erl", 7}
          )

        assert js =~
                 "\nif (Bitstring.isMatchContext(x0)) { x1 = Bitstring.#{method}(x0); } else { " <>
                   ~s/Interpreter.setFrameLocation("m.erl", 7);\nx1 = Erlang["#{name}\/1"](x0); }\n/
      end
    end

    test "byte_size and bit_size with a fail label jump only for a term" do
      for {name, method} <- [byte_size: "matchContextByteSize", bit_size: "matchContextBitSize"] do
        js = compile([{:gc_bif, name, {:f, 3}, 2, [{:x, 0}], {:x, 1}}], 1, {~c"m.erl", 7})

        assert js =~
                 "\nif (Bitstring.isMatchContext(x0)) { x1 = Bitstring.#{method}(x0); } else { " <>
                   ~s/try { x1 = Erlang["#{name}\/1"](x0); } / <>
                   "catch (error) { if (!(error instanceof HologramBoxedError)) throw error; " <>
                   "{label = 3; continue body;} } }\n"
      end
    end
  end

  describe "running" do
    @moduletag :tmp_dir

    test "integer segments with literal and dynamic sizes", %{tmp_dir: tmp_dir} do
      source = """
      -module(binaries_test_integer).
      -export([i/2]).
      i(X, N) -> <<X:8, X:N, X:N/unit:8, 7:4, X:16/signed>>.
      """

      binary = compile_erlang(source)
      assert_keys(binary, [:bs_create_bin])
      assert_segment_types(binary, [:integer])

      assert_runs_like_beam(
        source,
        [
          {:i, [1, 12]},
          {:i, [-1, 3]},
          {:i, [300, 0]},
          {:i, [1 <<< 70, 70]},
          {:i, [-(1 <<< 70), 2]}
        ],
        tmp_dir
      )
    end

    test "little and native integers", %{tmp_dir: tmp_dir} do
      source = """
      -module(binaries_test_endian).
      -export([e/2]).
      e(X, N) -> <<X:16/little, X:24/native, X:N/little, X:16/big-signed, X:N/native-unit:8>>.
      """

      assert_runs_like_beam(source, [{:e, [0xABCDEF, 24]}, {:e, [-2, 12]}, {:e, [5, 3]}], tmp_dir)
    end

    test "unaligned results", %{tmp_dir: tmp_dir} do
      source = """
      -module(binaries_test_unaligned).
      -export([u/2]).
      u(X, Y) -> <<X:3, X:5, X:1, Y/bits>>.
      """

      assert_runs_like_beam(
        source,
        [{:u, [5, <<1::3>>]}, {:u, [1, <<255, 1::1>>]}, {:u, [0, <<>>]}],
        tmp_dir
      )
    end

    test "float segments", %{tmp_dir: tmp_dir} do
      source = """
      -module(binaries_test_float).
      -export([f/2]).
      f(F, N) -> <<F:16/float, F:32/float, F:64/float, F:N/float, F:32/float-little>>.
      """

      binary = compile_erlang(source)
      assert_segment_types(binary, [:float])

      assert_runs_like_beam(
        source,
        [
          {:f, [1.5, 64]},
          {:f, [-0.0, 16]},
          {:f, [3, 32]},
          {:f, [1.0e300, 32]},
          {:f, [-1.0e300, 16]},
          {:f, [1.0e-7, 64]},
          {:f, [630_918_205_588_208_619_497_209_109_652_036_999_327, 64]}
        ],
        tmp_dir
      )
    end

    test "binary and string segments", %{tmp_dir: tmp_dir} do
      source = """
      -module(binaries_test_binary).
      -export([b/2]).
      b(B, N) -> <<"ab", B:2/binary, B:N/binary, B:N/bits, 0, B/binary>>.
      """

      binary = compile_erlang(source)
      assert_segment_types(binary, [:binary, :string])

      assert_runs_like_beam(
        source,
        [{:b, [<<1, 2, 3>>, 3]}, {:b, [<<1, 2>>, 1]}, {:b, ["żółw", 0]}],
        tmp_dir
      )
    end

    test "append", %{tmp_dir: tmp_dir} do
      source = """
      -module(binaries_test_append).
      -export([a/2]).
      a(B, X) -> <<B/binary, X:8>>.
      """

      binary = compile_erlang(source)
      assert_segment_types(binary, [:append])

      assert_runs_like_beam(
        source,
        [{:a, [<<1, 2>>, 3]}, {:a, [<<>>, 3]}, {:a, [:a, 3]}, {:a, [<<1::3>>, 3]}],
        tmp_dir
      )
    end

    test "accumulator loop whose result is appended to twice", %{tmp_dir: tmp_dir} do
      source = """
      -module(binaries_test_acc_loop).
      -export([f/1]).
      f(L) -> A = acc(L, <<>>), {A, <<A/binary, 1>>, <<A/binary, 2>>, A}.
      acc([H | T], Acc) -> acc(T, <<Acc/binary, H:8>>);
      acc([], Acc) -> Acc.
      """

      binary = compile_erlang(source)

      acc_types =
        binary
        |> BeamFile.read()
        |> Map.fetch!(:functions)
        |> Enum.filter(&(&1.name == :acc and &1.arity == 2))
        |> segment_types()

      assert :append in acc_types or :private_append in acc_types,
             "no append segment in acc/2: #{inspect(acc_types)}"

      assert_runs_like_beam(
        source,
        [{:f, [[]]}, {:f, [[1, 2, 3]]}, {:f, [Enum.map(1..300, &rem(&1, 256))]}],
        tmp_dir
      )
    end

    # OTP 28.5.0.6 and later compile a hand-written accumulator loop with a plain append,
    # while a binary comprehension still gets bs_init_writable and private_append.
    test "binary comprehension", %{tmp_dir: tmp_dir} do
      source = """
      -module(binaries_test_acc).
      -export([acc/1]).
      acc(L) -> << <<H:8>> || H <- L >>.
      """

      binary = compile_erlang(source)
      assert_keys(binary, [:bs_init_writable, :bs_create_bin])
      assert_segment_types(binary, [:private_append])

      assert_runs_like_beam(
        source,
        [{:acc, [[]]}, {:acc, [[1, 2, 3]]}, {:acc, [Enum.to_list(1..300)]}, {:acc, [[1, :a]]}],
        tmp_dir
      )
    end

    test "utf segments", %{tmp_dir: tmp_dir} do
      source = """
      -module(binaries_test_utf).
      -export([u/1]).
      u(X) -> <<X/utf8, X/utf16, X/utf16-little, X/utf32, X/utf32-little>>.
      """

      binary = compile_erlang(source)
      assert_segment_types(binary, [:utf8, :utf16, :utf32])

      calls =
        for x <- [0, 0x7F, 0x80, 0x7FF, 0x800, 0xFFFF, 0x10000, 0x10FFFF, 0xD800, 0x110000, -1],
            do: {:u, [x]}

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "errors, in the BEAM's check order", %{tmp_dir: tmp_dir} do
      source = """
      -module(binaries_test_errors).
      -export([e1/2, e2/2, e3/2, e4/2, e5/2, e6/2, e7/2, e8/1, e9/2, e10/1, e11/1, e12/2, e13/1, e14/2]).
      e1(A, B) -> <<A:8, B/binary>>.
      e2(X, S) -> <<1, X:2/binary, 1:S>>.
      e3(Y, S) -> <<Y/binary, 1:S>>.
      e4(V, N) -> <<V:N/float>>.
      e5(A, N) -> <<A:8, 1.0:N/float>>.
      e6(A, V) -> <<A:8, V/utf16>>.
      e7(A, B) -> <<A/utf16, B/utf8>>.
      e8(N) -> <<1:N/unit:8>>.
      e9(B, N) -> <<B:N/binary>>.
      e10(B) -> <<1, B/binary>>.
      e11(X) -> <<X:64/float>>.
      e12(B, N) -> <<B:N/bits>>.
      e13(N) -> <<1:N/unit:256>>.
      e14(N, S) -> <<1:N, 1:S>>.
      """

      assert_runs_like_beam(
        source,
        [
          {:e1, [:a, :b]},
          {:e2, [<<1>>, :a]},
          {:e3, [<<1::3>>, :a]},
          {:e3, [:a, :a]},
          {:e4, [:a, 24]},
          {:e5, [:a, 24]},
          {:e6, [:a, :a]},
          {:e7, [0xD800, :a]},
          {:e8, [1 <<< 59]},
          {:e8, [-1]},
          {:e9, [<<1, 2>>, 3]},
          {:e10, [<<1::3>>]},
          {:e11, [1 <<< 1024]},
          {:e9, [<<1>>, 1 <<< 59]},
          {:e12, [<<1>>, 1 <<< 59]},
          {:e13, [1 <<< 56]},
          {:e14, [(1 <<< 35) + 1, :a]},
          {:e14, [1 <<< 59, :a]}
        ],
        tmp_dir
      )
    end

    test "a failed construction in a guard jumps", %{tmp_dir: tmp_dir} do
      source = """
      -module(binaries_test_guard).
      -export([f/1]).
      f(X) when <<X:8>> =:= <<1>> -> yes; f(_) -> no.
      """

      assert_runs_like_beam(source, [{:f, [1]}, {:f, [2]}, {:f, [:a]}], tmp_dir)
    end

    test "a bitstring pattern taking the whole argument", %{tmp_dir: tmp_dir} do
      source = """
      -module(binaries_test_whole).
      -export([g0/1]).
      g0(<<R/bits>>) -> R; g0(_) -> no.
      """

      binary = compile_erlang(source)

      assert_keys(binary, [{:test, :bs_start_match3}, :bs_get_tail])

      assert_runs_like_beam(
        source,
        [{:g0, [<<1, 2, 3>>]}, {:g0, [<<1, 2::3>>]}, {:g0, ["żółw"]}, {:g0, [:a]}],
        tmp_dir
      )
    end

    # No module in OTP 28 or 29 has bs_start_match4 with a fail label, so the code is written by
    # hand: f returns the tail of a bitstring and no for anything else.
    test "bs_start_match4 with a fail label", %{tmp_dir: tmp_dir} do
      body = [
        {:bs_start_match4, {:f, 3}, 1, {:x, 0}, {:x, 1}},
        {:bs_get_tail, {:x, 1}, {:x, 0}, 1},
        :return,
        {:label, 3},
        {:move, {:atom, :no}, {:x, 0}},
        :return
      ]

      beam_file =
        beam_file(:binaries_test_start_match4, [
          %{name: :f, arity: 1, entry: 2, fail: 1, location: nil, body: body}
        ])

      assert run_js(beam_file, [{:f, [<<1, 2::3>>]}, {:f, [:a]}], tmp_dir) == [
               {:ok, <<1, 2::3>>},
               {:ok, :no}
             ]
    end

    # erlc emits bs_get_position and bs_set_position only beside bs_match, so the code is written
    # by hand, with the position passed in as a JS number: f returns {the tail from that
    # position, the tail from the saved position 0}.
    test "bs_get_position and bs_set_position", %{tmp_dir: tmp_dir} do
      body = [
        {:test, :bs_start_match3, {:f, 1}, 2, [x: 0], {:x, 2}},
        {:bs_get_position, {:x, 2}, {:x, 3}, 4},
        {:bs_set_position, {:x, 2}, {:x, 1}},
        {:bs_get_tail, {:x, 2}, {:x, 0}, 4},
        {:bs_set_position, {:tr, {:x, 2}, :any}, {:x, 3}},
        {:bs_get_tail, {:x, 2}, {:x, 1}, 4},
        {:put_tuple2, {:x, 0}, {:list, [{:x, 0}, {:x, 1}]}},
        :return
      ]

      beam_file =
        beam_file(:binaries_test_position, [
          %{name: :f, arity: 2, entry: 2, fail: 1, location: nil, body: body}
        ])

      assert run_js(
               beam_file,
               [{:f, [<<1, 2, 3>>, {:js, "3"}]}, {:f, ["żółw", {:js, "16"}]}],
               tmp_dir
             ) == [
               {:ok, {<<8, 16, 3::5>>, <<1, 2, 3>>}},
               {:ok, {"ółw", "żółw"}}
             ]
    end

    test "fixed-size integer and binary matches", %{tmp_dir: tmp_dir} do
      source = """
      -module(binaries_test_match_integer).
      -export([a/1, l/1, n/1]).
      a(<<A:1, B:7, C:64/little-signed, D:100, F:2/binary-unit:3, E/bits>>) -> {A, B, C, D, F, E};
      a(_) -> no.
      l(<<X:16/little, Y:12/little, Z:12/little-signed, W:8/native, V:16/signed, R/bits>>) ->
          {X, Y, Z, W, V, R};
      l(_) -> no.
      n(<<_:3, X:12/little, Y:16/little-signed, Z:32, W:31/signed, R/bits>>) -> {X, Y, Z, W, R};
      n(_) -> no.
      """

      binary = compile_erlang(source)

      assert_match_commands(binary, [
        :ensure_at_least,
        :skip,
        :get_tail,
        :binary,
        {:integer, []},
        {:integer, [:little]},
        {:integer, [:little, :signed]},
        {:integer, [:native]},
        {:integer, [:signed]}
      ])

      bytes = for i <- 1..25, into: <<>>, do: <<i * 37>>
      ones = :binary.copy(<<255>>, 25)

      calls =
        for name <- [:a, :l, :n],
            arg <- [
              bytes,
              ones,
              <<bytes::binary, 5::3>>,
              binary_part(bytes, 0, 22),
              binary_part(ones, 0, 9),
              <<>>,
              "żółw żółw żółw żółw żółw",
              :a
            ],
            do: {name, [arg]}

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "clauses that fall through to the next one", %{tmp_dir: tmp_dir} do
      source = """
      -module(binaries_test_match_clauses).
      -export([b/1, c/1, p/1]).
      b(<<1, 2, X:16/little, R/binary>>) -> {first, X, R};
      b(<<A:4, _:4, B/binary>>) -> {second, A, B};
      b(_) -> no.
      c(<<"abc", R/binary>>) -> {abc, R};
      c(<<"ab", R/binary>>) -> {ab, R};
      c(_) -> no.
      p(<<"abcde", R/bits>>) -> R;
      p(_) -> no.
      """

      binary = compile_erlang(source)
      assert_keys(binary, [:bs_set_position])
      assert_match_commands(binary, [:"=:="])

      assert_runs_like_beam(
        source,
        [
          {:b, [<<1, 2, 3, 4, 5>>]},
          {:b, [<<1, 2, 3>>]},
          {:b, [<<1>>]},
          {:b, [<<1, 2, 3, 4, 5::3>>]},
          {:b, [<<1::4>>]},
          {:b, [<<>>]},
          {:b, [:a]},
          {:c, ["abcd"]},
          {:c, ["abd"]},
          {:c, ["ab"]},
          {:c, ["a"]},
          {:c, ["xbc"]},
          {:c, [:a]},
          {:p, ["abcde"]},
          {:p, [<<"abcdef", 1::3>>]},
          {:p, ["abcdf"]},
          {:p, ["bbcde"]},
          {:p, ["abcd"]},
          {:p, [:a]}
        ],
        tmp_dir
      )
    end

    test "no matching clause raises FunctionClauseError with the argument", %{tmp_dir: tmp_dir} do
      source = """
      -module(binaries_test_match_no_clause).
      -export([e/1, w/1]).
      e(<<X:3/binary, Y:2/bits, _/bits>>) -> {X, Y}.
      w(B) -> try e(B) catch error:function_clause:St -> [{_, _, Args, _} | _] = St, Args end.
      """

      calls = [{:e, [<<1, 2, 3, 4>>]}, {:e, [<<1, 2, 3>>]}, {:e, [:a]}]
      arg_calls = [{:w, [<<1, 2, 3>>]}, {:w, [:a]}]

      assert_runs_like_beam(source, calls ++ arg_calls, tmp_dir)
    end

    test "a match context passed to local calls", %{tmp_dir: tmp_dir} do
      source = """
      -module(binaries_test_match_calls).
      -export([d/2, s/1, a/1, g/1, t/1]).
      d(<<X:8, R/binary>>, Acc) -> d(R, Acc + X);
      d(<<>>, Acc) -> Acc.
      s(B) -> s1(B, []).
      s1(<<X:8, R/binary>>, Acc) when X > 10 -> s1(R, [X | Acc]);
      s1(<<_:8, R/binary>>, Acc) -> s2(R, Acc);
      s1(<<>>, Acc) -> Acc.
      s2(<<Y:16, R/binary>>, Acc) -> s1(R, [Y | Acc]);
      s2(_, Acc) -> {short, Acc}.
      a(B) when is_bitstring(B) -> [X || <<X:8>> <= B].
      g(B) -> [X || <<X:8>> <= B].
      t(<<A:8, R/bits>>) when A > 1 -> t2(R);
      t(_) -> no.
      t2(<<B:4, R/bits>>) -> {B, R};
      t2(R) -> {rest, R}.
      """

      binary = compile_erlang(source)
      assert_start_match4_modes(binary, [:no_fail, :resume])

      assert_runs_like_beam(
        source,
        [
          {:d, [<<1, 2, 3>>, 0]},
          {:d, [<<>>, 5]},
          {:d, [<<1, 2::3>>, 0]},
          {:s, [<<20, 30, 1, 2, 3, 40, 5, 6>>]},
          {:s, [<<20, 1, 2>>]},
          {:s, [<<20, 5>>]},
          {:a, [<<1, 2, 3>>]},
          {:a, [<<1, 2, 3::4>>]},
          {:a, [<<>>]},
          {:g, [<<1, 2>>]},
          {:g, [:a]},
          {:t, [<<5, 6, 7>>]},
          {:t, [<<5, 1::3>>]},
          {:t, [<<1, 2>>]},
          {:t, [:a]}
        ],
        tmp_dir
      )
    end

    test "a pattern binding both the tail and the whole binary", %{tmp_dir: tmp_dir} do
      source = """
      -module(binaries_test_match_whole).
      -export([u/1]).
      u(<<_:8, R/binary>> = B) -> {R, B};
      u(_) -> no.
      """

      assert_runs_like_beam(
        source,
        [{:u, [<<1, 2, 3>>]}, {:u, [<<1>>]}, {:u, ["żółw"]}, {:u, [<<1, 2::3>>]}, {:u, [:a]}],
        tmp_dir
      )
    end

    test "byte_size and bit_size of a match context and of a term", %{tmp_dir: tmp_dir} do
      source = """
      -module(binaries_test_match_size).
      -export([a/1, h/1, v/1, b/1]).
      a(<<H:8, T/bits>>) -> {H, byte_size(T), T}.
      h(<<A:8, B/binary>>) when byte_size(B) > 2 -> {A, bit_size(B)};
      h(_) -> no.
      v(<<1:1, R/bits>>) -> {one, bit_size(R), byte_size(R)};
      v(<<0:1, R/bits>>) -> {zero, byte_size(R), bit_size(R)};
      v(_) -> empty.
      b(X) -> byte_size(X).
      """

      binary = compile_erlang(source)
      assert_keys(binary, [{:gc_bif, :byte_size}, {:gc_bif, :bit_size}])

      assert_runs_like_beam(
        source,
        [
          {:a, [<<1, 2, 3::4>>]},
          {:a, [<<1>>]},
          {:a, [:a]},
          {:h, [<<1, 2, 3, 4>>]},
          {:h, [<<1, 2, 3>>]},
          {:h, [<<1, 2, 3, 4::4>>]},
          {:h, [:a]},
          {:v, [<<0b1010_0000, 1, 2::3>>]},
          {:v, [<<0b0110_0000>>]},
          {:v, [<<1::1>>]},
          {:v, [<<>>]},
          {:b, [<<1, 2, 3::4>>]},
          {:b, [:a]}
        ],
        tmp_dir
      )
    end

    test "a too-large size in a guard jumps", %{tmp_dir: tmp_dir} do
      source = """
      -module(binaries_test_guard_size).
      -export([f/1]).
      f(N) when <<1:N>> =:= <<1>> -> yes; f(_) -> no.
      """

      assert_runs_like_beam(source, [{:f, [1]}, {:f, [1 <<< 59]}], tmp_dir)
    end
  end
end
