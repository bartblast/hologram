defmodule Hologram.Compiler.Bytecode.Instructions.BinariesTest do
  use Hologram.Test.BasicCase, async: true
  import Bitwise
  import Hologram.Test.BytecodeRunner

  alias Hologram.Commons.SystemUtils
  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Instructions.Binaries
  alias Hologram.Compiler.Bytecode.Instructions.Calls
  alias Hologram.Compiler.Bytecode.Instructions.Collections
  alias Hologram.Compiler.Bytecode.Instructions.Moves
  alias Hologram.Compiler.Bytecode.UnsupportedError

  @families [Moves, Calls, Collections, Binaries]

  # The full Erlang/OTP version, like [29, 2], which System.otp_release/0 doesn't give.
  @otp_version [:code.root_dir(), "releases", System.otp_release(), "OTP_VERSION"]
               |> Path.join()
               |> File.read!()
               |> String.trim()
               |> String.split(".")
               |> Enum.map(&String.to_integer/1)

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

  defp reverse_bytes(binary) do
    binary
    |> :binary.bin_to_list()
    |> Enum.reverse()
    |> :binary.list_to_bin()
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

    test "bs_create_bin with a fail label jumps when the build fails, building no error" do
      body = [create_bin({:f, 3}, [[{:atom, :integer}, 1, 1, nil, {:x, 0}, {:integer, 8}]])]
      js = compile(body, 1, {~c"m.erl", 7})

      assert js =~
               ~s/case 2:\n{const b = Bitstring.buildInGuard([["integer", 1, 1, false, x0, c0]]); / <>
                 "if (b === null) {label = 3; continue body;} x0 = b;}\n"

      refute js =~ "try {"
      refute js =~ "setFrameLocation"
    end

    test "bs_create_bin with a fail label at the func_info label raises function_clause" do
      body = [create_bin({:f, 1}, [[{:atom, :integer}, 1, 1, nil, {:x, 0}, {:integer, 8}]])]

      assert compile(body) =~
               ~s/{const b = Bitstring.buildInGuard([["integer", 1, 1, false, x0, c0]]); / <>
                 ~s/if (b === null) return Interpreter.raiseFunctionClause("m", "f", [x0], null, null); / <>
                 "x0 = b;}\n"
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

    test "bs_start_match3 without a fail label raises UnsupportedError" do
      instruction = {:test, :bs_start_match3, {:f, 0}, 1, [x: 0], {:x, 1}}

      assert_raise UnsupportedError,
                   "the bytecode compiler can't compile #{inspect(instruction)}, in :m.f/1",
                   fn -> compile([instruction]) end
    end

    test "bs_start_match4 without a fail label raises UnsupportedError" do
      instruction = {:bs_start_match4, {:f, 0}, 1, {:x, 0}, {:x, 1}}

      assert_raise UnsupportedError,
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

    test "bs_set_position with a literal position raises UnsupportedError" do
      assert_raise UnsupportedError,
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

    test "bs_match with an integer wider than the BEAM's integers" do
      js =
        compile(
          [
            bs_match({:f, 3}, [
              {:ensure_at_least, 8_388_488, 1},
              {:integer, 2, {:literal, []}, 4_194_240, 1, {:x, 0}},
              {:integer, 2, {:literal, [:signed, :little]}, 524_281, 8, {:x, 0}}
            ])
          ],
          2
        )

      assert js =~
               "\nx0 = Bitstring.matchInteger(x1, 4194240, false, false);\n" <>
                 "{const v = Bitstring.matchIntegerChecked(x1, 4194248, true, true); " <>
                 "if (v === null) {label = 3; continue body;} x0 = v;}\n"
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

    test "bs_match with =:= over 31 bits raises UnsupportedError" do
      instruction = bs_match({:f, 3}, [{:ensure_at_least, 32, 1}, {:"=:=", nil, 32, 1}])

      assert_raise UnsupportedError,
                   "the bytecode compiler can't compile #{inspect(instruction)}, in :m.f/2",
                   fn -> compile([instruction], 2) end
    end

    test "bs_match without a fail label raises UnsupportedError" do
      instruction = bs_match({:f, 0}, [{:ensure_at_least, 8, 1}, {:skip, 8}])

      assert_raise UnsupportedError,
                   "the bytecode compiler can't compile #{inspect(instruction)}, in :m.f/2",
                   fn -> compile([instruction], 2) end
    end

    test "bs_get_integer2 with a register size and a local fail label" do
      body = [
        {:test, :bs_get_integer2, {:f, 3}, 2,
         [{:tr, {:x, 1}, :any}, {:x, 0}, 1, {:field_flags, []}], {:x, 2}}
      ]

      assert compile(body, 2) =~
               "\n{const n = Bitstring.matchSize(x1, x0, 1); " <>
                 "const v = n < 0 ? null : Bitstring.matchIntegerChecked(x1, n, false, false); " <>
                 "if (v === null) {label = 3; continue body;} x2 = v;}\n"
    end

    test "bs_get_integer2 with a literal size and signed, little and native flags" do
      js =
        compile(
          [
            {:test, :bs_get_integer2, {:f, 3}, 2,
             [{:x, 1}, {:integer, 16}, 1, {:field_flags, [:little, :signed]}], {:x, 2}},
            {:test, :bs_get_integer2, {:f, 3}, 2,
             [{:x, 1}, {:x, 0}, 8, {:field_flags, [:native]}], {:x, 2}}
          ],
          2
        )

      assert js =~ "\nconst c0 = Type.integer(16n);\n"

      assert js =~
               "\n{const n = Bitstring.matchSize(x1, c0, 1); " <>
                 "const v = n < 0 ? null : Bitstring.matchIntegerChecked(x1, n, true, true); " <>
                 "if (v === null) {label = 3; continue body;} x2 = v;}\n" <>
                 "{const n = Bitstring.matchSize(x1, x0, 8); " <>
                 "const v = n < 0 ? null : Bitstring.matchIntegerChecked(x1, n, false, true); " <>
                 "if (v === null) {label = 3; continue body;} x2 = v;}\n"
    end

    test "bs_get_integer2 failing to the func_info label with Dst in the size register" do
      body = [
        {:test, :bs_get_integer2, {:f, 1}, 2, [{:x, 1}, {:x, 0}, 1, {:field_flags, []}], {:x, 0}}
      ]

      assert compile(body, 2) =~
               "\n{const n = Bitstring.matchSize(x1, x0, 1); " <>
                 "const v = n < 0 ? null : Bitstring.matchIntegerChecked(x1, n, false, false); " <>
                 ~s/if (v === null) return Interpreter.raiseFunctionClause("m", "f", [x0, x1], null, null); / <>
                 "x0 = v;}\n"
    end

    test "bs_get_float2 with a register size and a literal size and the little flag" do
      js =
        compile(
          [
            {:test, :bs_get_float2, {:f, 3}, 2,
             [{:tr, {:x, 1}, :any}, {:x, 0}, 1, {:field_flags, []}], {:x, 2}},
            {:test, :bs_get_float2, {:f, 3}, 2,
             [{:x, 1}, {:integer, 64}, 1, {:field_flags, [:little]}], {:x, 2}}
          ],
          2
        )

      assert js =~ "\nconst c0 = Type.integer(64n);\n"

      assert js =~
               "\n{const n = Bitstring.matchSize(x1, x0, 1); " <>
                 "const v = n < 0 ? null : Bitstring.matchFloat(x1, n, false); " <>
                 "if (v === null) {label = 3; continue body;} x2 = v;}\n" <>
                 "{const n = Bitstring.matchSize(x1, c0, 1); " <>
                 "const v = n < 0 ? null : Bitstring.matchFloat(x1, n, true); " <>
                 "if (v === null) {label = 3; continue body;} x2 = v;}\n"
    end

    test "bs_get_float2 failing to the func_info label with Dst in the size register" do
      body = [
        {:test, :bs_get_float2, {:f, 1}, 2, [{:x, 1}, {:x, 0}, 1, {:field_flags, []}], {:x, 0}}
      ]

      assert compile(body, 2) =~
               "\n{const n = Bitstring.matchSize(x1, x0, 1); " <>
                 "const v = n < 0 ? null : Bitstring.matchFloat(x1, n, false); " <>
                 ~s/if (v === null) return Interpreter.raiseFunctionClause("m", "f", [x0, x1], null, null); / <>
                 "x0 = v;}\n"
    end

    test "bs_get_binary2 with a register size and a literal size" do
      js =
        compile(
          [
            {:test, :bs_get_binary2, {:f, 3}, 2,
             [{:tr, {:x, 1}, :any}, {:x, 0}, 3, {:field_flags, []}], {:x, 2}},
            {:test, :bs_get_binary2, {:f, 3}, 2, [{:x, 1}, {:integer, 2}, 8, {:field_flags, []}],
             {:x, 2}}
          ],
          2
        )

      assert js =~ "\nconst c0 = Type.integer(2n);\n"

      assert js =~
               "\n{const n = Bitstring.matchSize(x1, x0, 3); " <>
                 "if (n < 0) {label = 3; continue body;} x2 = Bitstring.matchBitstring(x1, n);}\n" <>
                 "{const n = Bitstring.matchSize(x1, c0, 8); " <>
                 "if (n < 0) {label = 3; continue body;} x2 = Bitstring.matchBitstring(x1, n);}\n"
    end

    test "bs_get_binary2 failing to the func_info label with Dst in the size register" do
      body = [
        {:test, :bs_get_binary2, {:f, 1}, 2, [{:x, 1}, {:x, 0}, 8, {:field_flags, []}], {:x, 0}}
      ]

      assert compile(body, 2) =~
               "\n{const n = Bitstring.matchSize(x1, x0, 8); " <>
                 ~s/if (n < 0) return Interpreter.raiseFunctionClause("m", "f", [x0, x1], null, null); / <>
                 "x0 = Bitstring.matchBitstring(x1, n);}\n"
    end

    test "bs_get_binary2 with size all" do
      body = [
        {:test, :bs_get_binary2, {:f, 3}, 2, [{:x, 1}, {:atom, :all}, 8, {:field_flags, []}],
         {:x, 0}}
      ]

      assert compile(body, 2) =~
               "\n{const n = x1.bitCount - x1.offset; " <>
                 "if (n % 8 !== 0) {label = 3; continue body;} " <>
                 "x0 = Bitstring.matchBitstring(x1, n);}\n"
    end

    test "bs_skip_bits2 with a register size and a literal size" do
      js =
        compile(
          [
            {:test, :bs_skip_bits2, {:f, 3},
             [{:tr, {:x, 1}, :any}, {:x, 0}, 4, {:field_flags, []}]},
            {:test, :bs_skip_bits2, {:f, 3}, [{:x, 1}, {:integer, 5}, 1, {:field_flags, []}]}
          ],
          2
        )

      assert js =~ "\nconst c0 = Type.integer(5n);\n"

      assert js =~
               "\n{const n = Bitstring.matchSize(x1, x0, 4); " <>
                 "if (n < 0) {label = 3; continue body;} x1.offset += n;}\n" <>
                 "{const n = Bitstring.matchSize(x1, c0, 1); " <>
                 "if (n < 0) {label = 3; continue body;} x1.offset += n;}\n"
    end

    test "bs_skip_bits2 failing to the func_info label" do
      body = [{:test, :bs_skip_bits2, {:f, 1}, [{:x, 1}, {:x, 0}, 1, {:field_flags, []}]}]

      assert compile(body, 2) =~
               "\n{const n = Bitstring.matchSize(x1, x0, 1); " <>
                 ~s/if (n < 0) return Interpreter.raiseFunctionClause("m", "f", [x0, x1], null, null); / <>
                 "x1.offset += n;}\n"
    end

    test "bs_skip_bits2 with size all" do
      body = [{:test, :bs_skip_bits2, {:f, 3}, [{:x, 1}, {:atom, :all}, 8, {:field_flags, []}]}]

      assert compile(body, 2) =~
               "\nif ((x1.bitCount - x1.offset) % 8 !== 0) {label = 3; continue body;} " <>
                 "x1.offset = x1.bitCount;\n"
    end

    test "variable-size gets and skips without a fail label raise UnsupportedError" do
      flags = {:field_flags, []}

      for instruction <- [
            {:test, :bs_get_integer2, {:f, 0}, 2, [{:x, 1}, {:x, 0}, 1, flags], {:x, 2}},
            {:test, :bs_get_binary2, {:f, 0}, 2, [{:x, 1}, {:x, 0}, 8, flags], {:x, 2}},
            {:test, :bs_get_float2, {:f, 0}, 2, [{:x, 1}, {:x, 0}, 1, flags], {:x, 2}},
            {:test, :bs_get_binary2, {:f, 0}, 2, [{:x, 1}, {:atom, :all}, 8, flags], {:x, 2}},
            {:test, :bs_skip_bits2, {:f, 0}, [{:x, 1}, {:x, 0}, 1, flags]},
            {:test, :bs_skip_bits2, {:f, 0}, [{:x, 1}, {:atom, :all}, 1, flags]}
          ] do
        assert_raise UnsupportedError,
                     "the bytecode compiler can't compile #{inspect(instruction)}, in :m.f/2",
                     fn -> compile([instruction], 2) end
      end
    end

    test "bs_match_string interns the string" do
      body = [
        {:test, :bs_match_string, {:f, 3},
         [{:tr, {:x, 1}, :any}, 19, {:string, <<0x61, 0x62, 0xA0>>}]}
      ]

      js = compile(body, 2)

      assert js =~ ~s/\nconst c0 = Bitstring.fromHex("6162a0", 0);\n/
      assert js =~ "\nif (!Bitstring.matchString(x1, 19, c0)) {label = 3; continue body;}\n"
    end

    test "bs_match_string failing to the func_info label" do
      body = [{:test, :bs_match_string, {:f, 1}, [{:x, 1}, 16, {:string, "ab"}]}]

      assert compile(body, 2) =~
               "\nif (!Bitstring.matchString(x1, 16, c0)) " <>
                 ~s/return Interpreter.raiseFunctionClause("m", "f", [x0, x1], null, null);\n/
    end

    test "bs_match_string without a fail label raises UnsupportedError" do
      instruction = {:test, :bs_match_string, {:f, 0}, [{:x, 1}, 16, {:string, "ab"}]}

      assert_raise UnsupportedError,
                   "the bytecode compiler can't compile #{inspect(instruction)}, in :m.f/2",
                   fn -> compile([instruction], 2) end
    end

    test "bs_get_utf8, bs_get_utf16 and bs_get_utf32 with byte order flags" do
      js =
        compile(
          [
            {:test, :bs_get_utf8, {:f, 3},
             [{:tr, {:x, 1}, :any}, 2, {:field_flags, []}, {:x, 2}]},
            {:test, :bs_get_utf8, {:f, 3}, [{:x, 1}, 2, {:field_flags, [:little]}, {:x, 2}]},
            {:test, :bs_get_utf16, {:f, 3}, [{:x, 1}, 2, {:field_flags, []}, {:x, 2}]},
            {:test, :bs_get_utf16, {:f, 3}, [{:x, 1}, 2, {:field_flags, [:little]}, {:x, 2}]},
            {:test, :bs_get_utf32, {:f, 3}, [{:x, 1}, 2, {:field_flags, []}, {:x, 2}]},
            {:test, :bs_get_utf32, {:f, 3}, [{:x, 1}, 2, {:field_flags, [:native]}, {:x, 2}]}
          ],
          2
        )

      jump = "{label = 3; continue body;}"

      assert js =~
               "\n{const v = Bitstring.matchUtf8(x1); if (v === null) #{jump} x2 = v;}\n" <>
                 "{const v = Bitstring.matchUtf8(x1); if (v === null) #{jump} x2 = v;}\n" <>
                 "{const v = Bitstring.matchUtf16(x1, false); if (v === null) #{jump} x2 = v;}\n" <>
                 "{const v = Bitstring.matchUtf16(x1, true); if (v === null) #{jump} x2 = v;}\n" <>
                 "{const v = Bitstring.matchUtf32(x1, false); if (v === null) #{jump} x2 = v;}\n" <>
                 "{const v = Bitstring.matchUtf32(x1, true); if (v === null) #{jump} x2 = v;}\n"
    end

    test "bs_skip_utf8, bs_skip_utf16 and bs_skip_utf32" do
      js =
        compile(
          [
            {:test, :bs_skip_utf8, {:f, 3}, [{:tr, {:x, 1}, :any}, 2, {:field_flags, []}]},
            {:test, :bs_skip_utf16, {:f, 3}, [{:x, 1}, 2, {:field_flags, [:little]}]},
            {:test, :bs_skip_utf32, {:f, 3}, [{:x, 1}, 2, {:field_flags, []}]}
          ],
          2
        )

      assert js =~
               "\nif (Bitstring.matchUtf8(x1) === null) {label = 3; continue body;}\n" <>
                 "if (Bitstring.matchUtf16(x1, true) === null) {label = 3; continue body;}\n" <>
                 "if (Bitstring.matchUtf32(x1, false) === null) {label = 3; continue body;}\n"
    end

    test "bs_get_utf8 failing to the func_info label with Dst in the match context register" do
      body = [{:test, :bs_get_utf8, {:f, 1}, [{:x, 1}, 2, {:field_flags, []}, {:x, 1}]}]

      assert compile(body, 2) =~
               "\n{const v = Bitstring.matchUtf8(x1); " <>
                 ~s/if (v === null) return Interpreter.raiseFunctionClause("m", "f", [x0, x1], null, null); / <>
                 "x1 = v;}\n"
    end

    test "UTF gets and skips without a fail label raise UnsupportedError" do
      flags = {:field_flags, []}

      for {get, skip} <- [
            bs_get_utf8: :bs_skip_utf8,
            bs_get_utf16: :bs_skip_utf16,
            bs_get_utf32: :bs_skip_utf32
          ],
          instruction <- [
            {:test, get, {:f, 0}, [{:x, 1}, 2, flags, {:x, 2}]},
            {:test, skip, {:f, 0}, [{:x, 1}, 2, flags]}
          ] do
        assert_raise UnsupportedError,
                     "the bytecode compiler can't compile #{inspect(instruction)}, in :m.f/2",
                     fn -> compile([instruction], 2) end
      end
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
                   "if (!(Type.isBitstring(x0))) {label = 3; continue body;}\n" <>
                   ~s/x1 = Erlang["#{name}\/1"](x0); }\n/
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

    @float_source """
    -module(binaries_test_float).
    -export([f/2]).
    f(F, N) -> <<F:16/float, F:32/float, F:64/float, F:N/float, F:32/float-little>>.
    """

    @float_calls [
      {:f, [1.5, 64]},
      {:f, [-0.0, 16]},
      {:f, [3, 32]},
      {:f, [1.0e300, 32]},
      {:f, [-1.0e300, 16]},
      {:f, [1.0e-7, 64]}
    ]

    @float_big_integer_call {:f, [630_918_205_588_208_619_497_209_109_652_036_999_327, 64]}

    if SystemUtils.otp_version() >= 29 do
      test "float segments", %{tmp_dir: tmp_dir} do
        assert_segment_types(compile_erlang(@float_source), [:float])

        assert_runs_like_beam(@float_source, [@float_big_integer_call | @float_calls], tmp_dir)
      end
    else
      # The client converts integers of 2^64 or more to floats the way Erlang/OTP 29 does, while
      # Erlang/OTP 28 rounds at each 64-bit digit, so that call is checked against 29's result.
      test "float segments", %{tmp_dir: tmp_dir} do
        binary = compile_erlang(@float_source)
        assert_segment_types(binary, [:float])

        assert_runs_like_beam(@float_source, @float_calls, tmp_dir)

        assert run_js(binary, [@float_big_integer_call], tmp_dir) == [
                 {:ok,
                  <<124, 0, 127, 128, 0, 0, 71, 253, 170, 102, 210, 199, 221, 247, 71, 253, 170,
                    102, 210, 199, 221, 247, 0, 0, 128, 127>>}
               ]
      end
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

    # Guards that build binaries, one segment type each. The integer segment's size is an argument,
    # so its size can fail too.
    @guard_build_source """
    -module(binaries_test_guard_build).
    -export([a/1, b/2, f/1, i/2, s/1, u/1]).
    a(X) when <<X/binary, 1>> =/= <<1>> -> yes; a(_) -> no.
    b(X, N) when <<X:N/binary>> =:= <<"a">> -> yes; b(_, _) -> no.
    f(X) when <<X/float>> =/= <<>> -> yes; f(_) -> no.
    i(X, N) when <<X:N>> =:= <<1>> -> yes; i(_, _) -> no.
    s(X) when <<X:3/float>> =/= <<>> -> yes; s(_) -> no.
    u(X) when <<X/utf8>> =:= <<"a">> -> yes; u(_) -> no.
    """

    @holding_guard_build_calls [
      {:a, ["a"]},
      {:b, ["ab", 1]},
      {:f, [1.5]},
      {:i, [1, 8]},
      {:i, [2, 8]},
      {:u, [?a]}
    ]

    # The calls of @guard_build_source whose construction raises.
    @failing_guard_build_calls [
      {:a, [:a]},
      {:a, [<<1::3>>]},
      {:b, [:a, 1]},
      {:b, ["a", 2]},
      {:f, [:a]},
      {:f, [1 <<< 1100]},
      {:i, [:a, 8]},
      {:i, [1.0, 8]},
      {:i, [1, :a]},
      {:i, [1, -1]},
      {:i, [1, 1 <<< 59]},
      {:i, [1, (1 <<< 35) + 1]},
      {:s, [1.0]},
      {:u, [:a]},
      {:u, [-1]},
      {:u, [0xD800]},
      {:u, [0x110000]}
    ]

    test "a failed construction in a guard jumps", %{tmp_dir: tmp_dir} do
      source = """
      -module(binaries_test_guard).
      -export([f/1]).
      f(X) when <<X:8>> =:= <<1>> -> yes; f(_) -> no.
      """

      assert_runs_like_beam(source, [{:f, [1]}, {:f, [2]}, {:f, [:a]}], tmp_dir)
    end

    test "guards that build binaries", %{tmp_dir: tmp_dir} do
      bodies =
        @guard_build_source
        |> compile_erlang()
        |> BeamFile.read()
        |> Map.get(:functions)
        |> Map.new(&{&1.name, &1.body})

      for name <- [:a, :b, :f, :i, :s, :u] do
        assert Enum.any?(
                 bodies[name],
                 &match?({:bs_create_bin, {:f, l}, _, _, _, _, _} when l > 0, &1)
               ),
               "no guard construction in #{name}"
      end

      assert_runs_like_beam(
        @guard_build_source,
        @holding_guard_build_calls ++ @failing_guard_build_calls,
        tmp_dir
      )
    end

    test "a guard whose construction fails builds no error", %{tmp_dir: tmp_dir} do
      setup_js =
        ~s/Interpreter.raiseBitstringConstructionError = () => { throw new Error("built an error"); };/

      assert_runs_like_beam(@guard_build_source, @failing_guard_build_calls, tmp_dir,
        setup_js: setup_js
      )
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

      assert_match_commands(compile_erlang(source), [
        :ensure_at_least,
        :skip,
        :get_tail,
        :binary,
        {:integer, []},
        {:integer, [:little]},
        {:integer, [:little, :signed]},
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

    @native_source """
    -module(binaries_test_match_native).
    -export([w/1]).
    w(<<W:8/native, V:16/native-signed, R/bits>>) -> {W, V, R};
    w(_) -> no.
    """

    @native_calls [
      {:w, [<<1, 2, 3, 4>>]},
      {:w, [<<255, 254, 253>>]},
      {:w, [<<1, 2>>]},
      {:w, [:a]}
    ]

    if @otp_version >= [29, 2] do
      # Erlang/OTP 29.2 matches a native integer with bs_get_integer2, not a bs_match command.
      test "native integer matches with bs_get_integer2", %{tmp_dir: tmp_dir} do
        assert_keys(compile_erlang(@native_source), [{:test, :bs_get_integer2}])

        assert_runs_like_beam(@native_source, @native_calls, tmp_dir)
      end
    else
      test "native integer matches with a bs_match command", %{tmp_dir: tmp_dir} do
        binary = compile_erlang(@native_source)
        assert_match_commands(binary, [{:integer, [:native]}, {:integer, [:native, :signed]}])

        assert_runs_like_beam(@native_source, @native_calls, tmp_dir)
      end
    end

    test "variable-size integer matches", %{tmp_dir: tmp_dir} do
      source = """
      -module(binaries_test_get_integer).
      -export([f/2, l/2, u/2, lu/2, big/2]).
      f(N, B) -> case B of <<X:N, R/bits>> -> {X, R}; _ -> no end.
      l(N, B) -> case B of <<X:N/little-signed, R/bits>> -> {X, R}; _ -> no end.
      u(N, B) -> case B of <<_:3, X:N, R/bits>> -> {X, R}; _ -> no end.
      lu(N, B) -> case B of <<_:3, X:N/little-signed, R/bits>> -> {X, R}; _ -> no end.
      big(N, B) -> case B of <<X:N, _/bits>> when X > 100 -> big; _ -> {N, B} end.
      """

      binary = compile_erlang(source)
      assert_keys(binary, [{:test, :bs_get_integer2}])

      data = <<0xA5, 0x3C, 0xF0, 0x0F, 0x81, 0x7E, 0xC3, 0x5A, 0x99, 0x66, 0xFF, 0x01, 0x80, 7>>

      assert_runs_like_beam(
        source,
        [
          {:f, [0, data]},
          {:f, [7, data]},
          {:f, [33, data]},
          {:f, [100, data]},
          {:f, [112, data]},
          {:f, [113, data]},
          {:f, [-1, data]},
          {:f, [:a, data]},
          {:f, [1 <<< 70, data]},
          {:f, [8, :a]},
          {:l, [12, data]},
          {:l, [72, data]},
          {:l, [8, <<0xFF, 1::3>>]},
          {:u, [9, data]},
          {:u, [70, data]},
          {:u, [110, data]},
          {:lu, [12, data]},
          {:lu, [75, data]},
          {:lu, [110, data]},
          {:big, [8, <<200, 1>>]},
          {:big, [8, <<5, 1>>]},
          {:big, [9, <<5>>]}
        ],
        tmp_dir
      )
    end

    # The BEAM's integers hold magnitudes below 2^4194240, so a read of more bits than that fails
    # unless every extra bit is the fill bit: 0, or the sign bit when signed. Big-endian puts the
    # extra bits first, little-endian last. X rem 1000000007 keeps the results small.
    test "variable-size integers past the BEAM's integer limit", %{tmp_dir: tmp_dir} do
      source = """
      -module(binaries_test_get_integer_limit).
      -export([b/2, bs/2, l/2, ls/2, u/2, ul/2]).
      b(N, B) -> case B of <<X:N, R/bits>> -> {X rem 1000000007, R}; _ -> no end.
      bs(N, B) -> case B of <<X:N/signed, R/bits>> -> {X rem 1000000007, R}; _ -> no end.
      l(N, B) -> case B of <<X:N/little, R/bits>> -> {X rem 1000000007, R}; _ -> no end.
      ls(N, B) -> case B of <<X:N/little-signed, R/bits>> -> {X rem 1000000007, R}; _ -> no end.
      u(N, B) -> case B of <<_:3, X:N/signed, R/bits>> -> {X rem 1000000007, R}; _ -> no end.
      ul(N, B) -> case B of <<_:3, X:N/little-signed, R/bits>> -> {X rem 1000000007, R}; _ -> no end.
      """

      limit = 4_194_240
      n = 4_800_003
      extra = n - limit

      zeros = <<0::size(n)>>
      ones = <<-1::size(n)>>

      calls =
        for(
          name <- [:b, :bs, :l, :ls],
          size <- [limit + 1, n, 5_000_000],
          do: {name, [size, <<0::size(size)>>]}
        ) ++
          for(name <- [:b, :bs, :l, :ls], do: {name, [n, ones]}) ++
          for(name <- [:b, :bs, :l, :ls], do: {name, [n, <<zeros::bits, 5::5>>]}) ++
          [
            {:b, [limit, ones]},
            {:b, [n, <<1::1, 0::size(n - 1)>>]},
            {:b, [n, <<0::size(n - 8), 5>>]},
            {:b, [n, <<0::size(extra), -1::size(limit)>>]},
            {:bs, [n, <<1::1, 0::size(n - 1)>>]},
            {:bs, [n, <<0::1, 1::1, 0::size(n - 2)>>]},
            {:bs, [n, <<-1::size(n - 8), 0xFB>>]},
            {:bs, [n, <<-1::size(extra), 0::size(limit)>>]},
            {:bs, [n, <<-1::size(extra), 0::size(limit - 1), 1::1>>]},
            {:bs, [n, <<-1::size(n - 1), 0::1>>]},
            {:l, [n, <<0::size(n - 1), 1::1>>]},
            {:l, [n, <<5, 0::size(n - 8)>>]},
            {:ls, [n, <<0::size(n - 1), 1::1>>]},
            {:ls, [n, <<-1::size(n - 1), 0::1>>]},
            {:ls, [n, <<0xFB, -1::size(n - 8)>>]},
            {:ls, [n, <<0x05, -1::size(n - 8)>>]},
            {:ls, [n, <<0::size(limit), -1::size(extra)>>]},
            {:u, [n, <<0::3, ones::bits, 1::2>>]},
            {:u, [n, <<0::3, 1::1, 0::size(n - 1)>>]},
            {:ul, [n, <<0::3, 0xFB, -1::size(n - 8), 1::2>>]},
            {:ul, [n, <<0::3, 0::size(n - 1), 1::1>>]}
          ]

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    # A fixed size gives a bs_match, which the BEAM compiles without the check for a value that is too
    # big: the VM crashes on one. So those calls run only the JS, where the match fails like a
    # variable-size one.
    test "fixed-size integers past the BEAM's integer limit", %{tmp_dir: tmp_dir} do
      source = """
      -module(binaries_test_match_integer_limit).
      -export([a/1, b/1, ls/1, s/1]).
      a(<<X:4194241, _/bits>>) -> X rem 1000000007;
      a(<<_/bits>>) -> no.
      b(B) -> case B of <<A:8, X:524281/unit:8, C:8>> -> {A, X rem 1000000007, C}; _ -> no end.
      ls(B) -> case B of <<X:4194241/little-signed, R/bits>> -> {X rem 1000000007, R}; _ -> no end.
      s(B) -> case B of <<X:4194241/signed, R/bits>> -> {X rem 1000000007, R}; _ -> no end.
      """

      size = 4_194_241
      zeros = <<0::size(size)>>
      ones = <<-1::size(size)>>
      one_then_zeros = <<1::1, 0::size(size - 1)>>

      binary = compile_erlang(source)
      assert_keys(binary, [:bs_match])

      fitting_calls = [
        {:a, [zeros]},
        {:a, [<<0::1, -1::size(size - 1)>>]},
        {:b, [<<7, 0::size(4_194_248), 9>>]},
        {:b, [<<7, 0::8, -1::size(4_194_240), 9>>]},
        {:ls, [<<ones::bits, 5::5>>]},
        {:s, [<<ones::bits, 5::5>>]},
        {:s, [<<zeros::bits, 5::5>>]}
      ]

      assert_runs_like_beam(source, fitting_calls, tmp_dir)

      past_limit_calls = [
        {:a, [ones]},
        {:b, [<<7, -1::size(4_194_248), 9>>]},
        {:ls, [<<0::size(size - 1), 1::1>>]},
        {:s, [one_then_zeros]}
      ]

      assert run_js(binary, past_limit_calls, tmp_dir) == List.duplicate({:ok, :no}, 4)
    end

    # A float of 0 bits gives 0.0, one of 16, 32 or 64 bits matches unless it is an infinity or
    # NaN, and any other size fails. v's miss rebuilds x0 and jumps to function_clause, g's jumps
    # there straight, and both must leave the argument registers as they were.
    test "float matches", %{tmp_dir: tmp_dir} do
      source = """
      -module(binaries_test_get_float).
      -export([f/2, l/2, u/2, x64/1, x5/1, s/1, v/1, wv/1, g/1, wg/1]).
      f(N, B) -> case B of <<X:N/float, R/bits>> -> {X, R}; _ -> no end.
      l(N, B) -> case B of <<X:N/float-little, R/bits>> -> {X, R}; _ -> no end.
      u(N, B) -> case B of <<_:3, X:N/float, R/bits>> -> {X, R}; _ -> no end.
      x64(B) -> case B of <<X:64/float>> -> X; _ -> no end.
      x5(B) -> case B of <<X:5/float, _/bits>> -> X; _ -> no end.
      s(B) -> case B of <<_:32/float, R/bits>> -> R; _ -> no end.
      v(<<X:32/float, R/bits>>) -> {X, R}.
      wv(B) -> try v(B) catch error:function_clause:St -> [{_, _, Args, _} | _] = St, Args end.
      g([<<X:32/float, R/bits>> | _]) -> {X, R}.
      wg(B) -> try g(B) catch error:function_clause:St -> [{_, _, Args, _} | _] = St, Args end.
      """

      binary = compile_erlang(source)
      assert_keys(binary, [{:test, :bs_get_float2}])

      data = <<1.5::float-64, 7, 2::3>>
      half = <<0x3E, 0x00>>

      # Infinity, -infinity and NaN, plus a 16-bit NaN with only the lowest fraction bit set.
      special = [
        <<0x7C00::16>>,
        <<0xFC00::16>>,
        <<0x7E00::16>>,
        <<0x7C01::16>>,
        <<0x7F800000::32>>,
        <<0xFF800000::32>>,
        <<0x7FC00000::32>>,
        <<0x7FF0000000000000::64>>,
        <<0xFFF0000000000000::64>>,
        <<0x7FF8000000000000::64>>
      ]

      calls =
        [
          {:f, [0, data]},
          {:f, [0, <<>>]},
          {:f, [16, half]},
          {:f, [16, <<0x80, 0, 1>>]},
          {:f, [32, <<-2.25::float-32, 1::3>>]},
          {:f, [64, data]},
          {:f, [8, data]},
          {:f, [24, data]},
          {:f, [-1, data]},
          {:f, [:a, data]},
          {:f, [128, data]},
          {:f, [64, :a]},
          {:l, [16, <<0x00, 0x3E>>]},
          {:l, [32, <<-2.25::float-little-32>>]},
          {:l, [64, <<1.5::float-little-64, 3>>]},
          {:u, [16, <<0::3, half::bits, 5::5>>]},
          {:u, [32, <<0::3, -2.25::float-32, 1::1>>]},
          {:u, [64, <<0::3, data::bits>>]},
          {:x64, [<<1.5::float-64>>]},
          {:x64, [data]},
          {:x64, [<<0x7FF0000000000000::64>>]},
          {:x5, [data]},
          {:s, [<<-2.25::float-32, 1::2>>]},
          {:s, [<<0x7F800000::32, 1::2>>]},
          {:s, [<<0x7FC00000::32>>]},
          {:v, [<<-2.25::float-32, 1::2>>]},
          {:wv, [<<0x7F800000::32, 1::2>>]},
          {:wv, [<<1, 2>>]},
          {:g, [[<<-2.25::float-32, 1::2>>]]},
          {:wg, [[<<0x7FC00000::32>>, :a]]},
          {:wg, [[<<1>>]]}
        ] ++
          for(
            bits <- special,
            {name, bin} <- [
              f: bits,
              l: reverse_bytes(bits),
              u: <<0::3, bits::bits>>
            ],
            do: {name, [bit_size(bits), <<bin::bits, 9>>]}
          )

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "variable-size binary and skip matches", %{tmp_dir: tmp_dir} do
      source = """
      -module(binaries_test_get_binary).
      -export([b/2, b3/2, s/2, s4/2, g/1, w/1, t/1, wt/1]).
      b(N, B) -> case B of <<X:N/binary, R/bits>> -> {X, R}; _ -> no end.
      b3(N, B) -> case B of <<X:N/binary-unit:3, R/bits>> -> {X, R}; _ -> no end.
      s(N, B) -> case B of <<_:N, R/bits>> -> R; _ -> no end.
      s4(N, B) -> case B of <<_:N/unit:4, R/bits>> -> R; _ -> no end.
      g([<<N:8, X:N/binary, R/bits>> | _]) -> {X, R}.
      w(B) -> try g(B) catch error:function_clause:St -> [{_, _, Args, _} | _] = St, Args end.
      t(<<N:8, X:N, R:N/binary>>) -> {X, R}.
      wt(B) -> try t(B) catch error:function_clause:St -> [{_, _, Args, _} | _] = St, Args end.
      """

      binary = compile_erlang(source)

      assert_keys(binary, [
        {:test, :bs_get_integer2},
        {:test, :bs_get_binary2},
        {:test, :bs_skip_bits2}
      ])

      data = <<1, 2, 3, 4, 5::3>>

      assert_runs_like_beam(
        source,
        [
          {:b, [0, data]},
          {:b, [2, data]},
          {:b, [4, data]},
          {:b, [5, data]},
          {:b, [-1, data]},
          {:b, [:a, data]},
          {:b, [1 <<< 70, data]},
          {:b, [1, :a]},
          {:b3, [3, data]},
          {:b3, [11, data]},
          {:b3, [12, data]},
          {:s, [0, data]},
          {:s, [13, data]},
          {:s, [35, data]},
          {:s, [36, data]},
          {:s, [-1, data]},
          {:s, [:a, data]},
          {:s4, [3, data]},
          {:s4, [8, data]},
          {:s4, [9, data]},
          {:g, [[<<2, 7, 8, 9>>]]},
          {:g, [[<<0>>, :a]]},
          {:w, [[<<3, 7, 8>>]]},
          {:w, [[<<3, 7, 8>>, :a]]},
          {:t, [<<2, 1::2, 3::2>>]},
          {:wt, [<<2, 1::2, 3>>]},
          {:wt, [<<9, 1, 2>>]},
          {:wt, [<<8, 1, 2::3>>]},
          {:wt, [<<200, 1>>]}
        ],
        tmp_dir
      )
    end

    test "string matches", %{tmp_dir: tmp_dir} do
      source = """
      -module(binaries_test_match_string).
      -export([ms2/1, b/1, u/1, v/1, w/1, g/1, wg/1]).
      ms2(<<"0123456789abcdefgh", R/bits>>) -> R;
      ms2(_) -> no.
      b(<<"0123456789abcdefgh", 5:3, R/bits>>) -> R;
      b(_) -> no.
      u(<<_:3, "0123456789abcdefgh", R/bits>>) -> R;
      u(_) -> no.
      v(<<"0123456789abcdefgh", R/bits>>) -> R.
      w(B) -> try v(B) catch error:function_clause:St -> [{_, _, Args, _} | _] = St, Args end.
      g([<<"0123456789abcdefgh", R/bits>> | _]) -> R.
      wg(B) -> try g(B) catch error:function_clause:St -> [{_, _, Args, _} | _] = St, Args end.
      """

      binary = compile_erlang(source)
      assert_keys(binary, [{:test, :bs_match_string}])

      string = "0123456789abcdefgh"
      last_differs = "0123456789abcdefgx"

      calls = [
        {:ms2, [<<string::binary, 1, 2::3>>]},
        {:ms2, [string]},
        {:ms2, [<<"1", string::binary>>]},
        {:ms2, [<<last_differs::binary, 1>>]},
        {:ms2, ["0123456789abcdefg"]},
        {:ms2, [:a]},
        {:b, [<<string::binary, 5::3, 7::5>>]},
        {:b, [<<string::binary, 5::3>>]},
        {:b, [<<string::binary, 4::3, 7::5>>]},
        {:b, [<<last_differs::binary, 5::3>>]},
        {:b, [<<string::binary, 5::2>>]},
        {:b, [:a]},
        {:u, [<<6::3, string::binary, 9::4>>]},
        {:u, [<<0::3, string::binary>>]},
        {:u, [<<0::3, last_differs::binary, 9::4>>]},
        {:u, [<<0::3, "0123456789abcdefg", 1::7>>]},
        {:u, [:a]},
        {:v, [<<string::binary, 1::2>>]},
        {:w, [<<last_differs::binary, 1::2>>]},
        {:w, [<<"0123456789abcdefg">>]},
        {:w, [:a]},
        {:g, [[<<string::binary, 3>>]]},
        {:wg, [[<<last_differs::binary, 3>>, :a]]},
        {:wg, [[<<string::binary, 1::1>>, :a]]}
      ]

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    test "UTF matches", %{tmp_dir: tmp_dir} do
      source = """
      -module(binaries_test_match_utf).
      -export([u8/1, u16/1, u16l/1, u32/1, u32n/1, a/1, v/1, sk/1, two/1, many/1, w/1, w16/1,
               w32/1, wg/1]).
      u8(<<X/utf8, R/bits>>) -> {X, R}; u8(_) -> no.
      u16(<<X/utf16, R/bits>>) -> {X, R}; u16(_) -> no.
      u16l(<<X/utf16-little, R/bits>>) -> {X, R}; u16l(_) -> no.
      u32(<<X/utf32, R/bits>>) -> {X, R}; u32(_) -> no.
      u32n(<<X/utf32-native, R/bits>>) -> {X, R}; u32n(_) -> no.
      a(<<_:3, X/utf8, R/bits>>) -> {X, R}; a(_) -> no.
      v(<<_:3, R/bits>>) -> binaries_test_match_utf:u8(R).
      sk(<<_/utf8, _/utf16-little, _/utf32, R/bits>>) -> R; sk(_) -> no.
      two(<<_/utf8, _/utf8>>) -> ok; two(_) -> no.
      many(<<"ab", X/utf8, "cd", R/binary>>) -> {X, R}; many(_) -> no.
      u(<<X/utf8, R/bits>>) -> {X, R}.
      w(B) -> try u(B) catch error:function_clause:St -> [{_, _, Args, _} | _] = St, Args end.
      u16o(<<X/utf16, R/bits>>) -> {X, R}.
      w16(B) -> try u16o(B) catch error:function_clause:St -> [{_, _, Args, _} | _] = St, Args end.
      u32o(<<X/utf32-little, R/bits>>) -> {X, R}.
      w32(B) -> try u32o(B) catch error:function_clause:St -> [{_, _, Args, _} | _] = St, Args end.
      g([<<X/utf8, R/bits>> | _]) -> {X, R}.
      wg(B) -> try g(B) catch error:function_clause:St -> [{_, _, Args, _} | _] = St, Args end.
      """

      binary = compile_erlang(source)

      assert_keys(binary, [
        {:test, :bs_get_utf8},
        {:test, :bs_get_utf16},
        {:test, :bs_get_utf32},
        {:test, :bs_skip_utf8},
        {:test, :bs_skip_utf16},
        {:test, :bs_skip_utf32}
      ])

      invalid_utf8 = [
        <<>>,
        <<1::7>>,
        <<0x80>>,
        <<0xFF>>,
        <<0xC0, 0x80>>,
        <<0xE0, 0x80, 0x80>>,
        <<0xF0, 0x80, 0x80, 0x80>>,
        <<0xED, 0xA0, 0x80>>,
        <<0xF4, 0x90, 0x80, 0x80>>,
        <<0xE2, 0x82>>,
        <<0xE2, 0x41, 0x41>>
      ]

      calls =
        [
          {:u8, [<<"A", 1, 2>>]},
          {:u8, ["é!"]},
          {:u8, ["€"]},
          {:u8, ["😀x"]},
          {:u8, [<<0xF4, 0x8F, 0xBF, 0xBF>>]},
          {:u8, [<<0x41, 1::3>>]},
          {:u8, [:a]}
        ] ++
          Enum.map(invalid_utf8, &{:u8, [&1]}) ++
          [
            {:u16, [<<0x00E9::16, 7>>]},
            {:u16, [<<0xD83D::16, 0xDE00::16, 1::3>>]},
            {:u16, [<<0xDC00::16>>]},
            {:u16, [<<0xD83D::16>>]},
            {:u16, [<<0xD83D::16, 0x0041::16>>]},
            {:u16, [<<1::15>>]},
            {:u16l, [<<0x00E9::little-16>>]},
            {:u16l, [<<0xD83D::little-16, 0xDE00::little-16, 5>>]},
            {:u16l, [<<0xDC00::little-16>>]},
            {:u32, [<<0x1F600::32, 1::2>>]},
            {:u32, [<<0x10FFFF::32>>]},
            {:u32, [<<0xD800::32>>]},
            {:u32, [<<0x110000::32>>]},
            {:u32, [<<0xFFFFFFFF::32>>]},
            {:u32, [<<1::31>>]},
            {:u32n, [<<0x1F600::little-32>>]},
            {:u32n, [<<0x110000::little-32>>]},
            {:a, [<<5::3, "€", 1::2>>]},
            {:a, [<<5::3, 0xFF>>]},
            {:v, [<<5::3, "é", 1::2>>]},
            {:v, [<<5::3, 0xC0, 0x80>>]},
            {:sk, [<<"é", 0xD83D::little-16, 0xDE00::little-16, 0x41::32, 1::3>>]},
            {:sk, [<<"é", 0xDC00::little-16, 0x41::32>>]},
            {:sk, [<<"é", 0x41::little-16, 0x110000::32>>]},
            {:two, ["éé"]},
            {:two, ["é"]},
            {:two, [<<0xFF, 0x41>>]},
            {:many, ["ab€cdef"]},
            {:many, ["ab€cx"]},
            {:many, [<<"ab", 0xFF, "cd">>]},
            {:w, [<<0xFF, 0x41>>]},
            {:w, [<<1::7>>]},
            {:w16, [<<0xD83D::16, 0x0041::16>>]},
            {:w32, [<<0x110000::little-32>>]},
            {:wg, [[<<0xFF>>, :a]]},
            {:wg, [["é!", :a]]}
          ]

      assert_runs_like_beam(source, calls, tmp_dir)
    end

    # erlc 29 emits no size all for bs_get_binary2 or bs_skip_bits2, so the code is written by
    # hand: b returns {the rest, matched whole with the unit, the tail after it} and s the tail
    # after skipping the rest, or no when the rest isn't a multiple of the unit.
    test "bs_get_binary2 and bs_skip_bits2 with size all", %{tmp_dir: tmp_dir} do
      flags = {:field_flags, []}

      functions =
        for {name, unit} <- [b1: 1, b8: 8, s1: 1, s8: 8] do
          get =
            if name in [:b1, :b8] do
              [
                {:test, :bs_get_binary2, {:f, 3}, 2, [{:x, 1}, {:atom, :all}, unit, flags],
                 {:x, 2}},
                {:bs_get_tail, {:x, 1}, {:x, 1}, 3},
                {:put_tuple2, {:x, 0}, {:list, [{:x, 2}, {:x, 1}]}}
              ]
            else
              [
                {:test, :bs_skip_bits2, {:f, 3}, [{:x, 1}, {:atom, :all}, unit, flags]},
                {:bs_get_tail, {:x, 1}, {:x, 0}, 2}
              ]
            end

          body =
            [{:test, :bs_start_match3, {:f, 3}, 1, [x: 0], {:x, 1}}] ++
              get ++ [:return, {:label, 3}, {:move, {:atom, :no}, {:x, 0}}, :return]

          %{name: name, arity: 1, entry: 2, fail: 1, location: nil, body: body}
        end

      beam_file = beam_file(:binaries_test_all, functions)

      calls =
        for name <- [:b1, :b8, :s1, :s8],
            arg <- [<<1, 2, 3>>, <<1, 2::3>>, <<>>],
            do: {name, [arg]}

      assert run_js(beam_file, calls, tmp_dir) == [
               {:ok, {<<1, 2, 3>>, <<>>}},
               {:ok, {<<1, 2::3>>, <<>>}},
               {:ok, {<<>>, <<>>}},
               {:ok, {<<1, 2, 3>>, <<>>}},
               {:ok, :no},
               {:ok, {<<>>, <<>>}},
               {:ok, <<>>},
               {:ok, <<>>},
               {:ok, <<>>},
               {:ok, <<>>},
               {:ok, :no},
               {:ok, <<>>}
             ]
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
