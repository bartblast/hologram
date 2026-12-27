defmodule Hologram.Compiler.Bytecode.Instructions.RecordsTest do
  use Hologram.Test.BasicCase, async: true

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
  defp function(body, location) do
    %{
      name: :f,
      arity: 1,
      entry: 2,
      fail: 1,
      location: location,
      body: body ++ [{:label, 3}, :return]
    }
  end

  defp compile(body, location \\ nil) do
    :m
    |> beam_file([function(body, location)])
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
                 ~s/return Interpreter.raiseFunctionClause(m, "f", [x0]);\n/
    end

    test "is_record_accessible external" do
      assert compile([{:test, :is_record_accessible, {:f, 3}, {:x, 0}, {:atom, :external}}]) =~
               "\nif (!Interpreter.isNativeRecordAccessible(x0, null)) {label = 3; continue body;}\n"
    end

    test "is_record_accessible auto_local passes the current module" do
      assert compile([{:test, :is_record_accessible, {:f, 3}, {:x, 0}, {:atom, :auto_local}}]) =~
               ~s/\nif (!Interpreter.isNativeRecordAccessible(x0, m)) {label = 3; continue body;}\n/
    end

    test "get_record_field in a body raises from the function's frame" do
      body = [
        {:test, :get_record_field, {:f, 0}, {:x, 0}, {:atom, :point}, {:atom, :x}, {:x, 0}}
      ]

      assert compile(body, {~c"m.erl", 5}) =~
               ~s/\nInterpreter.setFrameLocation("m.erl", 5);\n/ <>
                 ~s/x0 = Interpreter.getNativeRecordField(x0, null, "point", "x", true);\n/
    end

    test "get_record_field anonymous" do
      assert compile([
               {:test, :get_record_field, {:f, 0}, {:x, 0}, {:atom, :_}, {:atom, :x}, {:x, 1}}
             ]) =~
               ~s/\nx1 = Interpreter.getNativeRecordField(x0, null, null, "x", true);\n/
    end

    test "get_record_field external" do
      assert compile([
               {:test, :get_record_field, {:f, 0}, {:tr, {:x, 0}, :any},
                {:literal, {:other, :pt}}, {:atom, :a}, {:x, 1}}
             ]) =~
               ~s/\nx1 = Interpreter.getNativeRecordField(x0, "other", "pt", "a", true);\n/
    end

    test "get_record_field in a guard jumps on failure" do
      assert compile([
               {:test, :get_record_field, {:f, 3}, {:x, 0}, {:atom, :point}, {:atom, :x}, {:x, 0}}
             ]) =~
               ~s/\n{\nconst v = Interpreter.getNativeRecordField(x0, null, "point", "x", false);\n/ <>
                 "if (v === undefined) {label = 3; continue body;}\nx0 = v;\n}\n"
    end

    test "get_record_field with the fail label at the func_info label raises function_clause" do
      assert compile([
               {:test, :get_record_field, {:f, 1}, {:x, 0}, {:atom, :point}, {:atom, :x}, {:x, 1}}
             ]) =~
               "\nif (v === undefined) " <>
                 ~s/return Interpreter.raiseFunctionClause(m, "f", [x0]);\n/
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
      raise_js = ~s/return Interpreter.raiseFunctionClause(m, "f", [x0]);\n/

      assert js =~ "\nif (!Type.isNativeRecord(x0)) " <> raise_js
      assert js =~ "\nif (v0 === undefined) " <> raise_js
    end

    test "put_record local create raises from the function's frame" do
      body = [
        {:put_record, {:f, 0}, {:atom, :point}, nil, {:x, 0},
         {:list, [atom: :x, integer: 1, atom: :y, x: 0]}}
      ]

      assert compile(body, {~c"m.erl", 5}) =~
               ~s/\nInterpreter.setFrameLocation("m.erl", 5);\n/ <>
                 ~s/x0 = Interpreter.createNativeRecord(m, "point", false, ["x", "y"], [c0, x0], true);\n/
    end

    test "put_record external create" do
      assert compile([
               {:put_record, {:f, 0}, {:literal, {:other, :pt}}, nil, {:x, 1},
                {:list, [atom: :a, x: 0]}}
             ]) =~
               ~s/\nx1 = Interpreter.createNativeRecord("other", "pt", true, ["a"], [x0], true);\n/
    end

    test "put_record local update raises from the function's frame" do
      body = [
        {:put_record, {:f, 0}, {:atom, :point}, {:tr, {:x, 0}, :any}, {:x, 0},
         {:list, [atom: :x, x: 1, atom: :y, x: 0]}}
      ]

      assert compile(body, {~c"m.erl", 5}) =~
               ~s/\nInterpreter.setFrameLocation("m.erl", 5);\n/ <>
                 ~s/x0 = Interpreter.updateNativeRecord(x0, ["x", "y"], [x1, x0], true);\n/
    end

    test "put_record anonymous update" do
      assert compile([
               {:put_record, {:f, 0}, {:atom, :_}, {:x, 0}, {:x, 1}, {:list, [atom: :x, x: 2]}}
             ]) =~ ~s/\nx1 = Interpreter.updateNativeRecord(x0, ["x"], [x2], true);\n/
    end

    test "put_record external update" do
      assert compile([
               {:put_record, {:f, 0}, {:literal, {:other, :pt}}, {:x, 0}, {:x, 0},
                {:list, [atom: :a, x: 1]}}
             ]) =~ ~s/\nx0 = Interpreter.updateNativeRecord(x0, ["a"], [x1], true);\n/
    end

    test "put_record create with a fail label jumps on failure" do
      body = [
        {:put_record, {:f, 3}, {:atom, :point}, nil, {:x, 0}, {:list, [atom: :x, integer: 1]}}
      ]

      js = compile(body, {~c"m.erl", 5})

      assert js =~
               ~s/\n{\nconst v = Interpreter.createNativeRecord(m, "point", false, ["x"], [c0], false);\n/ <>
                 "if (v === undefined) {label = 3; continue body;}\nx0 = v;\n}\n"

      refute js =~ "setFrameLocation"
    end

    test "put_record update with a fail label writes the source register only on success" do
      body = [
        {:put_record, {:f, 3}, {:atom, :point}, {:x, 0}, {:x, 0}, {:list, [atom: :x, x: 1]}}
      ]

      js = compile(body, {~c"m.erl", 5})

      assert js =~
               ~s/\n{\nconst v = Interpreter.updateNativeRecord(x0, ["x"], [x1], false);\n/ <>
                 "if (v === undefined) {label = 3; continue body;}\nx0 = v;\n}\n"

      refute js =~ "setFrameLocation"
    end

    test "put_record with the fail label at the func_info label raises function_clause" do
      assert compile([
               {:put_record, {:f, 1}, {:atom, :point}, {:x, 0}, {:x, 0},
                {:list, [atom: :x, x: 1]}}
             ]) =~
               "\nif (v === undefined) " <>
                 ~s/return Interpreter.raiseFunctionClause(m, "f", [x0]);\nx0 = v;\n/
    end
  end

  # OTP 28 has no native records.
  if String.to_integer(System.otp_release()) >= 29 do
    import Hologram.Test.BytecodeRunner

    defp bodies(binary), do: Map.new(BeamFile.read(binary).functions, &{&1.name, &1.body})

    defp put_record_with_fail_label?(body),
      do: Enum.any?(body, &match?({:put_record, {:f, label}, _, _, _, _} when label != 0, &1))

    defp record(module, name, exported?, pairs),
      do: Hologram.NativeRecord.from_parts(module, name, exported?, pairs)

    describe "running" do
      @moduletag :tmp_dir

      @other_source """
      -module(records_test_other).
      -export_record([pt]).
      -record #pt{a}.
      -record #hidden{a}.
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

      test "guard field read", %{tmp_dir: tmp_dir} do
        source = """
        -module(records_test_guard_read).
        -export([big/1]).
        -record #point{x}.
        big(T) when T#point.x > 1 -> yes; big(_) -> no.
        """

        assert Enum.any?(
                 bodies(compile_erlang(source)).big,
                 &match?(
                   {:test, :get_record_field, {:f, label}, _src, _id, _field, _dst}
                   when label != 0,
                   &1
                 )
               )

        calls = [
          {:big, [record(:records_test_guard_read, :point, false, x: 2)]},
          {:big, [record(:records_test_guard_read, :point, false, x: 1)]},
          {:big, [record(:records_test_guard_read, :point, false, y: 2)]},
          {:big, [{:point, 2}]}
        ]

        assert_runs_like_beam(source, calls, tmp_dir)
      end

      test "body field reads", %{tmp_dir: tmp_dir} do
        source = """
        -module(records_test_read).
        -export([local/1, anon/1, remote/1]).
        -record #point{x}.
        local(T) -> T#point.x.
        anon(T) -> T#_.x.
        remote(T) -> T#records_test_other:pt.a.
        """

        bodies = bodies(compile_erlang(source))

        for fun <- [:local, :anon, :remote] do
          assert bodies
                 |> Map.fetch!(fun)
                 |> Enum.any?(
                   &match?({:test, :get_record_field, {:f, 0}, _src, _id, _field, _dst}, &1)
                 )
        end

        own = record(:records_test_read, :point, false, x: 1)
        other_point = record(:records_test_other, :point, false, x: 2)
        other_point_without_x = record(:records_test_other, :point, false, y: 2)
        own_pt = record(:records_test_read, :pt, false, x: 3)
        exported_pt = record(:records_test_other, :pt, true, a: 4)
        unexported_pt = record(:records_test_other, :pt, false, a: 4)
        exported_pt_without_a = record(:records_test_other, :pt, true, b: 4)

        calls = [
          {:local, [own]},
          {:local, [other_point]},
          {:local, [other_point_without_x]},
          {:local, [own_pt]},
          {:local, [{:point, 1}]},
          {:anon, [own]},
          {:anon, [own_pt]},
          {:anon, [unexported_pt]},
          {:anon, [{:point, 1}]},
          {:remote, [exported_pt]},
          {:remote, [unexported_pt]},
          {:remote, [own_pt]},
          {:remote, [exported_pt_without_a]},
          {:remote, [%{a: 1}]}
        ]

        assert_runs_like_beam(source, calls, tmp_dir,
          other_modules: [compile_erlang(@other_source)]
        )
      end

      test "local create", %{tmp_dir: tmp_dir} do
        source = """
        -module(records_test_create).
        -export([default/1, given/2]).
        -record #point{x = 0, y}.
        default(Y) -> #point{y = Y}.
        given(X, Y) -> #point{x = X, y = Y}.
        """

        bodies = bodies(compile_erlang(source))

        for fun <- [:default, :given] do
          assert bodies
                 |> Map.fetch!(fun)
                 |> Enum.any?(&match?({:put_record, {:f, 0}, {:atom, :point}, nil, _, _}, &1))
        end

        assert_runs_like_beam(source, [{:default, [2]}, {:given, [1, 2]}], tmp_dir)
      end

      test "external create", %{tmp_dir: tmp_dir} do
        source = """
        -module(records_test_create_external).
        -export([exported/1, unexported/1, not_loaded/1, novalue/0, badfield/1]).
        exported(A) -> #records_test_other:pt{a = A}.
        unexported(A) -> #records_test_other:hidden{a = A}.
        not_loaded(A) -> #records_test_not_loaded:pt{a = A}.
        novalue() -> #records_test_other:pt{}.
        badfield(B) -> #records_test_other:pt{b = B}.
        """

        assert Enum.any?(
                 bodies(compile_erlang(source)).exported,
                 &match?({:put_record, {:f, 0}, {:literal, _id}, nil, _dst, _fields}, &1)
               )

        calls = [
          {:exported, [1]},
          {:unexported, [1]},
          {:not_loaded, [1]},
          {:novalue, []},
          {:badfield, [1]}
        ]

        assert_runs_like_beam(source, calls, tmp_dir,
          other_modules: [compile_erlang(@other_source)]
        )
      end

      test "updates", %{tmp_dir: tmp_dir} do
        source = """
        -module(records_test_update).
        -export([local/2, anon/2, remote/2]).
        -record #point{x, y}.
        local(T, X) -> T#point{x = X}.
        anon(T, X) -> T#_{x = X}.
        remote(T, A) -> T#records_test_other:pt{a = A}.
        """

        bodies = bodies(compile_erlang(source))

        for fun <- [:local, :anon, :remote] do
          assert bodies
                 |> Map.fetch!(fun)
                 |> Enum.any?(&match?({:put_record, {:f, 0}, _id, {:x, 0}, {:x, 0}, _fields}, &1))
        end

        own = record(:records_test_update, :point, false, x: 1, y: 2)
        own_pt = record(:records_test_update, :pt, false, x: 1)
        other_point = record(:records_test_other, :point, false, x: 1, y: 2)
        exported_pt = record(:records_test_other, :pt, true, a: 1)
        unexported_pt = record(:records_test_other, :pt, false, a: 1)
        exported_without_x = record(:records_test_other, :pt, true, a: 1)

        calls = [
          {:local, [own, 9]},
          {:local, [own_pt, 9]},
          {:local, [other_point, 9]},
          {:local, [{:point, 1, 2}, 9]},
          {:anon, [own, 9]},
          {:anon, [own_pt, 9]},
          {:anon, [unexported_pt, 9]},
          {:anon, [exported_without_x, 9]},
          {:anon, [%{x: 1}, 9]},
          {:remote, [exported_pt, 9]},
          {:remote, [unexported_pt, 9]},
          {:remote, [own_pt, 9]},
          {:remote, [{:pt, 1}, 9]}
        ]

        assert_runs_like_beam(source, calls, tmp_dir,
          other_modules: [compile_erlang(@other_source)]
        )
      end

      test "creates in a try whose catch ignores the error", %{tmp_dir: tmp_dir} do
        source = """
        -module(records_test_try_create).
        -export([local/0, exported/1, unexported/1, not_loaded/1, novalue/0, badfield/1]).
        -record #point{x, y = 0}.
        local() -> [try #point{x = 1} catch _:_ -> true end].
        exported(A) -> [try #records_test_other:pt{a = A} catch _:_ -> true end].
        unexported(A) -> [try #records_test_other:hidden{a = A} catch _:_ -> true end].
        not_loaded(A) -> [try #records_test_not_loaded:pt{a = A} catch _:_ -> true end].
        novalue() -> [try #records_test_other:pt{} catch _:_ -> true end].
        badfield(B) -> [try #records_test_other:pt{b = B} catch _:_ -> true end].
        """

        bodies = bodies(compile_erlang(source))

        calls = [
          {:local, []},
          {:exported, [1]},
          {:unexported, [1]},
          {:not_loaded, [1]},
          {:novalue, []},
          {:badfield, [1]}
        ]

        for {fun, _args} <- calls do
          assert bodies
                 |> Map.fetch!(fun)
                 |> put_record_with_fail_label?()
        end

        assert_runs_like_beam(source, calls, tmp_dir,
          other_modules: [compile_erlang(@other_source)]
        )
      end

      test "updates in a try whose catch ignores the error", %{tmp_dir: tmp_dir} do
        source = """
        -module(records_test_try_update).
        -export([local/2, anon/2, remote/2, source_read_after/1]).
        -record #point{x, y}.
        local(T, X) -> [try T#point{x = X} catch _:_ -> true end].
        anon(T, X) -> [try T#_{x = X} catch _:_ -> true end].
        remote(T, A) -> [try T#records_test_other:pt{a = A} catch _:_ -> true end].
        source_read_after(P) -> [try P#point{x = 1} catch _:_ -> true end | P].
        """

        bodies = bodies(compile_erlang(source))

        for fun <- [:local, :anon, :remote, :source_read_after] do
          assert bodies
                 |> Map.fetch!(fun)
                 |> put_record_with_fail_label?()
        end

        own = record(:records_test_try_update, :point, false, x: 5, y: 2)
        own_without_x = record(:records_test_try_update, :point, false, y: 2)
        own_pt = record(:records_test_try_update, :pt, false, x: 5)
        other_point = record(:records_test_other, :point, false, x: 5, y: 2)
        exported_pt = record(:records_test_other, :pt, true, a: 5)
        exported_pt_without_a = record(:records_test_other, :pt, true, b: 5)
        unexported_pt = record(:records_test_other, :pt, false, a: 5)

        calls = [
          {:local, [own, 9]},
          {:local, [own_without_x, 9]},
          {:local, [own_pt, 9]},
          {:local, [other_point, 9]},
          {:local, [{:point, 5, 2}, 9]},
          {:anon, [own, 9]},
          {:anon, [own_without_x, 9]},
          {:anon, [own_pt, 9]},
          {:anon, [other_point, 9]},
          {:anon, [%{x: 5}, 9]},
          {:remote, [exported_pt, 9]},
          {:remote, [exported_pt_without_a, 9]},
          {:remote, [unexported_pt, 9]},
          {:remote, [own_pt, 9]},
          {:remote, [{:pt, 5}, 9]},
          {:source_read_after, [own]},
          {:source_read_after, [own_without_x]}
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

      test "is_record calls", %{tmp_dir: tmp_dir} do
        source = """
        -module(records_test_calls).
        -export([isr/1, isr2/2, isr3/1, isr3v/3]).
        isr(T) -> is_record(T).
        isr2(T, N) -> is_record(T, N).
        isr3(T) -> is_record(T, records_test_calls, point).
        isr3v(T, M, N) -> is_record(T, M, N).
        """

        bodies = bodies(compile_erlang(source))

        assert Enum.any?(bodies.isr, &match?({:bif, :is_record, _fail, [_], _dst}, &1))
        assert Enum.any?(bodies.isr2, &match?({:bif, :is_record, _fail, [_, _], _dst}, &1))
        assert Enum.any?(bodies.isr3, &match?({:bif, :is_record, _fail, [_, _, _], _dst}, &1))

        assert Enum.any?(
                 bodies.isr3v,
                 &match?(
                   {call, 3, {:extfunc, :erlang, :is_record, 3}}
                   when call in [:call_ext, :call_ext_only],
                   &1
                 )
               )

        own = record(:records_test_calls, :point, false, x: 1)
        other = record(:records_test_other, :point, false, x: 1)

        one_arg_calls =
          for fun <- [:isr, :isr3],
              arg <- [own, other, {:point, 1}, %{x: 1}],
              do: {fun, [arg]}

        calls =
          one_arg_calls ++
            [
              {:isr2, [own, :point]},
              {:isr2, [other, :point]},
              {:isr2, [{:point, 1}, :point]},
              {:isr2, [%{x: 1}, :point]},
              {:isr2, [own, 1]},
              {:isr3v, [own, :records_test_calls, :point]},
              {:isr3v, [other, :records_test_calls, :point]},
              {:isr3v, [{:point, 1}, :point, 2]},
              {:isr3v, [own, 1, :point]},
              {:isr3v, [own, 1, 2]},
              {:isr3v, [{:point, 1}, :point, 2.0]}
            ]

        assert_runs_like_beam(source, calls, tmp_dir)
      end
    end
  end
end
