defmodule Hologram.Compiler.Bytecode.Instructions.RecordsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Instructions.Calls
  alias Hologram.Compiler.Bytecode.Instructions.Moves
  alias Hologram.Compiler.Bytecode.Instructions.Records

  @families [Moves, Calls, Records]

  defp beam_file(module, functions) do
    %BeamFile{
      module: module,
      exports: MapSet.new(functions, &{&1.name, &1.arity}),
      functions: functions
    }
  end

  # f/1 with entry label 2, fail label 1 and a local label 3 at the end.
  defp function(body) do
    %{
      name: :f,
      arity: 1,
      entry: 2,
      fail: 1,
      location: nil,
      body: body ++ [{:label, 3}, :return]
    }
  end

  defp compile(body) do
    :m
    |> beam_file([function(body)])
    |> Bytecode.compile(@families)
  end

  describe "encoding" do
    test "is_any_native_record" do
      assert compile([{:test, :is_record, {:f, 3}, {:x, 0}}]) =~
               "\nif (!Type.isNativeRecord(x0)) {label = 3; continue body;}\n"
    end

    test "is_native_record" do
      assert compile([
               {:test, :is_record, {:f, 3}, {:tr, {:x, 0}, :any}, {:atom, :other},
                {:atom, :point}}
             ]) =~
               ~s/\nif (!Interpreter.isNativeRecordOf(x0, "other", "point")) {label = 3; continue body;}\n/
    end

    test "is_record with the fail label at the func_info label raises function_clause" do
      assert compile([{:test, :is_record, {:f, 1}, {:x, 0}}]) =~
               "\nif (!Type.isNativeRecord(x0)) " <>
                 ~s/return Interpreter.raiseFunctionClause("m", "f", [x0], null, null);\n/
    end

    test "is_record_accessible external" do
      assert compile([{:test, :is_record_accessible, {:f, 3}, {:x, 0}, {:atom, :external}}]) =~
               "\nif (!Interpreter.isNativeRecordAccessible(x0, null)) {label = 3; continue body;}\n"
    end

    test "is_record_accessible auto_local passes the current module" do
      assert compile([{:test, :is_record_accessible, {:f, 3}, {:x, 0}, {:atom, :auto_local}}]) =~
               ~s/\nif (!Interpreter.isNativeRecordAccessible(x0, "m")) {label = 3; continue body;}\n/
    end

    test "get_record_elements with one field" do
      assert compile([
               {:get_record_elements, {:f, 3}, {:tr, {:x, 0}, :any},
                {:list, [{:atom, :x}, {:x, 1}]}}
             ]) =~
               "\n{\nif (!Type.isNativeRecord(x0)) {label = 3; continue body;}\n" <>
                 ~s/const v0 = Type.nativeRecordGet(x0, "x");\n/ <>
                 "if (v0 === undefined) {label = 3; continue body;}\nx1 = v0;\n}\n"
    end

    # As in OTP's own code for #point{x = X, y = Y}.
    test "get_record_elements with several fields reads all values before writing the source register" do
      assert compile([
               {:get_record_elements, {:f, 3}, {:x, 0},
                {:list, [{:atom, :y}, {:x, 0}, {:atom, :x}, {:x, 1}]}}
             ]) =~
               "\n{\nif (!Type.isNativeRecord(x0)) {label = 3; continue body;}\n" <>
                 ~s/const v0 = Type.nativeRecordGet(x0, "y");\n/ <>
                 "if (v0 === undefined) {label = 3; continue body;}\n" <>
                 ~s/const v1 = Type.nativeRecordGet(x0, "x");\n/ <>
                 "if (v1 === undefined) {label = 3; continue body;}\n" <>
                 "x0 = v0;\nx1 = v1;\n}\n"
    end

    test "get_record_elements with the fail label at the func_info label raises function_clause" do
      js = compile([{:get_record_elements, {:f, 1}, {:x, 0}, {:list, [{:atom, :x}, {:x, 1}]}}])
      raise_js = ~s/return Interpreter.raiseFunctionClause("m", "f", [x0], null, null);\n/

      assert js =~ "\nif (!Type.isNativeRecord(x0)) " <> raise_js
      assert js =~ "\nif (v0 === undefined) " <> raise_js
    end
  end

  # OTP 28 has no native records. Records reach the functions as args, since a module that builds
  # one doesn't compile yet: no family claims put_record.
  if String.to_integer(System.otp_release()) >= 29 do
    defp bodies(binary), do: Map.new(BeamFile.read(binary).functions, &{&1.name, &1.body})

    defp record(module, name, exported?, pairs),
      do: Hologram.NativeRecord.from_parts(module, name, exported?, pairs)

    describe "running" do
      @moduletag :tmp_dir

      @other_source """
      -module(records_test_other).
      -export_record([pt]).
      -record #pt{a}.
      """

      test "local match", %{tmp_dir: tmp_dir} do
        source = """
        -module(records_test_local).
        -export([match/1, getall/1, only/1]).
        -record #point{x, y}.
        match(#point{x = X}) -> X; match(_) -> no.
        getall(#point{x = X, y = Y}) -> {X, Y}; getall(_) -> no.
        only(#point{x = X}) -> X.
        """

        bodies = bodies(compile_erlang(source))

        assert Enum.any?(bodies.match, &match?({:test, :is_record, _fail, _src}, &1))
        assert Enum.any?(bodies.match, &match?({:test, :is_record, _fail, _src, _m, _n}, &1))

        # getall writes its source register.
        assert Enum.any?(
                 bodies.getall,
                 &match?({:get_record_elements, _fail, {:x, 0}, {:list, [_, {:x, 0} | _]}}, &1)
               )

        own = record(:records_test_local, :point, false, x: 1, y: 2)
        own_without_y = record(:records_test_local, :point, false, x: 1)
        other = record(:records_test_other, :point, true, x: 1, y: 2)

        calls =
          for fun <- [:match, :getall, :only],
              arg <- [own, own_without_y, other, {:point, 1, 2}, %{x: 1}],
              do: {fun, [arg]}

        assert_runs_like_beam(source, calls, tmp_dir)
      end

      test "anonymous match", %{tmp_dir: tmp_dir} do
        source = """
        -module(records_test_anonymous).
        -export([anon/1]).
        -record #point{x}.
        anon(#_{x = X}) -> X; anon(_) -> no.
        """

        assert Enum.any?(
                 bodies(compile_erlang(source)).anon,
                 &match?({:test, :is_record_accessible, _fail, _src, {:atom, :auto_local}}, &1)
               )

        calls = [
          {:anon, [record(:records_test_other, :pt, true, x: 1)]},
          {:anon, [record(:records_test_other, :pt, false, x: 1)]},
          {:anon, [record(:records_test_anonymous, :point, false, x: 1)]},
          {:anon, [record(:records_test_other, :pt, true, y: 1)]},
          {:anon, [{:pt, 1}]}
        ]

        assert_runs_like_beam(source, calls, tmp_dir)
      end

      test "remote match", %{tmp_dir: tmp_dir} do
        source = """
        -module(records_test_remote).
        -export([remote/1]).
        remote(#records_test_other:pt{a = A}) -> A; remote(_) -> no.
        """

        assert Enum.any?(
                 bodies(compile_erlang(source)).remote,
                 &match?({:test, :is_record_accessible, _fail, _src, {:atom, :external}}, &1)
               )

        calls = [
          {:remote, [record(:records_test_other, :pt, true, a: 1)]},
          {:remote, [record(:records_test_other, :pt, false, a: 1)]},
          {:remote, [record(:records_test_remote, :pt, true, a: 1)]},
          {:remote, [{:pt, 1}]}
        ]

        assert_runs_like_beam(source, calls, tmp_dir,
          other_modules: [compile_erlang(@other_source)]
        )
      end

      test "is_record guards", %{tmp_dir: tmp_dir} do
        source = """
        -module(records_test_guards).
        -export([any/1, given/1]).
        any(T) when is_record(T) -> yes; any(_) -> no.
        given(T) when is_record(T, records_test_guards, point) -> yes; given(_) -> no.
        """

        bodies = bodies(compile_erlang(source))

        assert Enum.any?(bodies.any, &match?({:test, :is_record, _fail, _src}, &1))
        assert Enum.any?(bodies.given, &match?({:test, :is_record, _fail, _src, _m, _n}, &1))

        own = record(:records_test_guards, :point, false, x: 1)
        own_other_name = record(:records_test_guards, :pt, false, x: 1)
        other = record(:records_test_other, :point, true, x: 1)

        calls =
          for fun <- [:any, :given],
              arg <- [own, own_other_name, other, {:point, 1}, %{x: 1}],
              do: {fun, [arg]}

        assert_runs_like_beam(source, calls, tmp_dir)
      end
    end
  end
end
