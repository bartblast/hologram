defmodule Hologram.Compiler.Bytecode.Instructions.CollectionsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Instructions.Calls
  alias Hologram.Compiler.Bytecode.Instructions.Collections
  alias Hologram.Compiler.Bytecode.Instructions.Moves

  @families [Moves, Calls, Collections]

  defp beam_file(module, functions) do
    %BeamFile{
      module: module,
      exports: MapSet.new(functions, &{&1.name, &1.arity}),
      functions: functions
    }
  end

  # f/arity with entry label 2, fail label 1 and a local label 3 at the end.
  defp function(body, arity) do
    %{
      name: :f,
      arity: arity,
      entry: 2,
      fail: 1,
      location: nil,
      body: body ++ [{:label, 3}, :return]
    }
  end

  defp compile(body, arity \\ 1) do
    :m
    |> beam_file([function(body, arity)])
    |> Bytecode.compile(@families)
  end

  defp assert_keys(binary, keys) do
    used = instruction_keys(binary)
    assert Enum.all?(keys, &(&1 in used)), "#{inspect(keys)} not all in #{inspect(used)}"
  end

  defp bodies(binary), do: Map.new(BeamFile.read(binary).functions, &{&1.name, &1.body})

  describe "encoding" do
    test "put_tuple2" do
      assert compile([{:put_tuple2, {:x, 1}, {:list, [{:x, 0}, {:tr, {:y, 0}, :any}]}}]) =~
               "\nx1 = Type.tuple([x0, y0]);\n"
    end

    test "put_tuple2 with a literal and a nil element interns them" do
      js = compile([{:put_tuple2, {:x, 0}, {:list, [{:atom, :a}, nil, {:literal, {1}}]}}])

      assert js =~ "\nconst c0 = Type.atom(\"a\"), c1 = Type.list([]), c2 = "
      assert js =~ "\nx0 = Type.tuple([c0, c1, c2]);\n"
    end

    test "put_tuple2 with no elements" do
      assert compile([{:put_tuple2, {:x, 0}, {:list, []}}]) =~ "\nx0 = Type.tuple([]);\n"
    end

    test "get_tuple_element" do
      assert compile([{:get_tuple_element, {:tr, {:x, 0}, :any}, 2, {:y, 1}}]) =~
               "\ny1 = Type.tupleGet(x0, 2);\n"
    end

    test "set_tuple_element" do
      assert compile([{:set_tuple_element, {:x, 1}, {:x, 0}, 2}], 2) =~
               "\n{const t = Type.tupleToArray(x0).slice(); t[2] = x1; x0 = Type.tuple(t);}\n"
    end

    test "set_tuple_element with a literal value" do
      assert compile([{:set_tuple_element, {:atom, :a}, {:x, 0}, 0}]) =~
               "\n{const t = Type.tupleToArray(x0).slice(); t[0] = c0; x0 = Type.tuple(t);}\n"
    end

    test "update_record with one update writes a 0-based index" do
      assert compile([
               {:update_record, {:atom, :reuse}, 3, {:tr, {:x, 0}, :any}, {:x, 1},
                {:list, [2, {:integer, 1}]}}
             ]) =~
               "\n{const t = Type.tupleToArray(x0).slice(); t[1] = c0; x1 = Type.tuple(t);}\n"
    end

    test "update_record with several updates" do
      assert compile(
               [
                 {:update_record, {:atom, :copy}, 4, {:x, 0}, {:x, 0},
                  {:list, [2, {:x, 1}, 4, {:atom, :b}]}}
               ],
               2
             ) =~
               "\n{const t = Type.tupleToArray(x0).slice(); t[1] = x1; t[3] = c0; " <>
                 "x0 = Type.tuple(t);}\n"
    end

    test "update_record gives the same JS for every hint" do
      [copy, reuse, inplace] =
        for hint <- [:copy, :reuse, :inplace] do
          compile([
            {:update_record, {:atom, hint}, 3, {:x, 0}, {:x, 0}, {:list, [2, {:atom, :b}]}}
          ])
        end

      assert copy == reuse
      assert reuse == inplace
    end

    # As in erl_lint, which updates x0 with a value from x0.
    test "update_record whose destination is a value register reads the value first" do
      assert compile(
               [
                 {:update_record, {:atom, :copy}, 3, {:x, 1}, {:x, 0},
                  {:list, [2, {:tr, {:x, 0}, :any}]}}
               ],
               2
             ) =~
               "\n{const t = Type.tupleToArray(x1).slice(); t[1] = x0; x0 = Type.tuple(t);}\n"
    end

    test "put_list" do
      assert compile([{:put_list, {:x, 0}, {:tr, {:x, 1}, :any}, {:x, 0}}], 2) =~
               "\nx0 = Type.cons(x0, x1);\n"
    end

    test "put_list with a nil tail" do
      js = compile([{:put_list, {:x, 0}, nil, {:x, 1}}])

      assert js =~ "\nconst c0 = Type.list([]);\n"
      assert js =~ "\nx1 = Type.cons(x0, c0);\n"
    end

    test "get_list" do
      assert compile([{:get_list, {:tr, {:x, 0}, :any}, {:x, 1}, {:y, 0}}]) =~
               "\n{const l = x0; x1 = Type.listHead(l); y0 = Type.listTail(l);}\n"
    end

    test "get_list whose head register is the source register" do
      assert compile([{:get_list, {:x, 0}, {:x, 0}, {:x, 1}}]) =~
               "\n{const l = x0; x0 = Type.listHead(l); x1 = Type.listTail(l);}\n"
    end

    test "get_hd" do
      assert compile([{:get_hd, {:tr, {:x, 0}, :any}, {:x, 0}}]) =~
               "\nx0 = Type.listHead(x0);\n"
    end

    test "get_tl" do
      assert compile([{:get_tl, {:x, 0}, {:y, 0}}]) =~ "\ny0 = Type.listTail(x0);\n"
    end

    test "is_record on any native record always jumps" do
      assert compile([{:test, :is_record, {:f, 3}, {:x, 0}}]) =~
               "\ncase 2:\n{label = 3; continue body;}\n"
    end

    test "is_record on a given native record always jumps" do
      assert compile([{:test, :is_record, {:f, 3}, {:x, 0}, {:atom, :m}, {:atom, :r}}]) =~
               "\ncase 2:\n{label = 3; continue body;}\n"
    end

    test "is_record with the fail label at the func_info label raises FunctionClauseError" do
      assert compile([{:test, :is_record, {:f, 1}, {:x, 0}}]) =~
               ~s/\nreturn Interpreter.raiseFunctionClauseError("m", "f", 1, [x0]);\n/
    end
  end

  describe "running" do
    @moduletag :tmp_dir

    test "tuple build and match", %{tmp_dir: tmp_dir} do
      source = """
      -module(collections_test_tuple).
      -export([t/1, w/1]).
      t({a, X, {Y}}) -> {X, Y, element(1, {X})}.
      w(X) -> {X, X}.
      """

      assert_keys(compile_erlang(source), [:put_tuple2, :get_tuple_element])

      assert_runs_like_beam(
        source,
        [{:t, [{:a, 1, {2}}]}, {:t, [{:b, 1, {2}}]}, {:t, [{:a, 1, 2}]}, {:w, [[1]]}],
        tmp_dir
      )
    end

    test "record update", %{tmp_dir: tmp_dir} do
      source = """
      -module(collections_test_record).
      -export([one/1, several/1, keep/1]).
      -record(r, {a, b, c}).
      one(#r{} = R) -> R#r{a = 1}.
      several(#r{} = R) -> R#r{a = 1, c = 3}.
      keep(#r{} = R) -> {R#r{a = 1}, R}.
      """

      binary = compile_erlang(source)
      assert_keys(binary, [:update_record])

      hints =
        for {_name, body} <- bodies(binary),
            {:update_record, {:atom, hint}, _size, _src, _dst, _updates} <- body,
            do: hint

      assert hints != []

      assert_runs_like_beam(
        source,
        [
          {:one, [{:r, :x, :y, :z}]},
          {:several, [{:r, :x, :y, :z}]},
          {:keep, [{:r, :x, :y, :z}]},
          {:one, [{:s, :x, :y, :z}]}
        ],
        tmp_dir
      )
    end

    test "list build and match, improper lists included", %{tmp_dir: tmp_dir} do
      source = """
      -module(collections_test_list).
      -export([l/1, b/2]).
      l([a | b]) -> [x | y]; l([a, b | c]) -> [x, y | z]; l(L) -> [L, L].
      b(H, T) -> [H | T].
      """

      assert_keys(compile_erlang(source), [:put_list, :get_list])

      assert_runs_like_beam(
        source,
        [
          {:l, [[:a | :b]]},
          {:l, [[:a, :b | :c]]},
          {:l, [[:a, :b]]},
          {:l, [:q]},
          {:b, [1, [2]]},
          {:b, [1, 2]},
          {:b, [1, []]}
        ],
        tmp_dir
      )
    end

    test "head and tail", %{tmp_dir: tmp_dir} do
      source = """
      -module(collections_test_hd_tl).
      -export([h/1, g/1]).
      h([H | _]) -> H.
      g([_ | T]) -> T.
      """

      assert_keys(compile_erlang(source), [:get_hd, :get_tl])

      assert_runs_like_beam(
        source,
        [
          {:h, [[1, 2]]},
          {:h, [[1 | 2]]},
          {:h, [[]]},
          {:g, [[1, 2]]},
          {:g, [[1 | 2]]},
          {:g, [[1]]}
        ],
        tmp_dir
      )
    end

    test "a list-walking recursion", %{tmp_dir: tmp_dir} do
      source = """
      -module(collections_test_reverse).
      -export([rev/1]).
      rev(L) -> rev(L, []).
      rev([], Acc) -> Acc; rev([H | T], Acc) -> rev(T, [H | Acc]).
      """

      assert_keys(compile_erlang(source), [:get_list, :put_list])

      assert_runs_like_beam(source, [{:rev, [Enum.to_list(1..1_000)]}], tmp_dir)
    end

    # OTP 29's compiler doesn't emit set_tuple_element, so the code is written by hand.
    # f is {setelement(1, T, a) with element 2 then set to b, T}. g sets element 2 of T itself
    # while y0 holds T too, which the BEAM never does, to check the tuple in y0 stays unchanged.
    test "set_tuple_element", %{tmp_dir: tmp_dir} do
      f_body = [
        {:allocate, 1, 1},
        {:move, {:x, 0}, {:y, 0}},
        {:move, {:x, 0}, {:x, 1}},
        {:move, {:integer, 1}, {:x, 0}},
        {:move, {:atom, :a}, {:x, 2}},
        {:call_ext, 3, {:extfunc, :erlang, :setelement, 3}},
        {:set_tuple_element, {:atom, :b}, {:x, 0}, 1},
        {:put_tuple2, {:x, 0}, {:list, [{:x, 0}, {:y, 0}]}},
        {:deallocate, 1},
        :return
      ]

      g_body = [
        {:move, {:x, 0}, {:y, 0}},
        {:set_tuple_element, {:atom, :b}, {:x, 0}, 1},
        {:put_tuple2, {:x, 0}, {:list, [{:x, 0}, {:y, 0}]}},
        :return
      ]

      beam_file =
        beam_file(:collections_test_set, [
          %{name: :f, arity: 1, entry: 2, fail: 1, location: nil, body: f_body},
          %{name: :g, arity: 1, entry: 4, fail: 3, location: nil, body: g_body}
        ])

      assert run_js(beam_file, [{:f, [{:x, :y, :z}]}, {:g, [{:x, :y, :z}]}], tmp_dir) == [
               {:ok, {{:a, :b, :z}, {:x, :y, :z}}},
               {:ok, {{:x, :b, :z}, {:x, :y, :z}}}
             ]
    end

    test "is_record on any native record fails for every term", %{tmp_dir: tmp_dir} do
      source = """
      -module(collections_test_native_record).
      -export([nr/1]).
      nr(X) when is_record(X) -> yes; nr(_) -> no.
      """

      binary = compile_erlang(source)
      assert Enum.any?(bodies(binary).nr, &match?({:test, :is_record, _fail, _src}, &1))

      assert_runs_like_beam(source, [{:nr, [{:r, 1}]}, {:nr, [%{a: 1}]}, {:nr, [:r]}], tmp_dir)
    end
  end
end
