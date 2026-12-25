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

  # Without a location the function is compiled with client stacktraces off, which leaves only the
  # instructions' own JS.
  defp compile(body, arity \\ 1, location \\ nil) do
    :m
    |> beam_file([function(body, arity, location)])
    |> Bytecode.compile(@families, stacktraces?: location != nil)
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
               "\nType.tupleSetInPlace(x0, 2, x1);\n"
    end

    test "set_tuple_element with a literal value" do
      assert compile([{:set_tuple_element, {:atom, :a}, {:x, 0}, 0}]) =~
               "\nType.tupleSetInPlace(x0, 0, c0);\n"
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

    test "put_map_assoc with one pair" do
      assert compile([
               {:put_map_assoc, {:f, 0}, {:x, 0}, {:x, 1}, 1, {:list, [{:atom, :a}, {:x, 0}]}}
             ]) =~ "\nx1 = Type.mapPut(x0, c0, x0);\n"
    end

    test "put_map_assoc with several pairs merges them in one copy" do
      assert compile(
               [
                 {:put_map_assoc, {:f, 0}, {:tr, {:x, 0}, :any}, {:x, 0}, 2,
                  {:list, [{:atom, :a}, {:integer, 1}, {:atom, :b}, {:x, 1}]}}
               ],
               2
             ) =~ "\nx0 = Type.mapMerge(x0, Type.map([[c0, c1], [c2, x1]]));\n"
    end

    test "put_map_assoc with a literal empty map source" do
      js =
        compile(
          [
            {:put_map_assoc, {:f, 0}, {:literal, %{}}, {:x, 0}, 2,
             {:list, [{:atom, :a}, {:x, 0}, {:atom, :b}, {:x, 1}]}}
          ],
          2
        )

      assert js =~ "\nconst c0 = Type.map([]), c1 = "
      assert js =~ "\nx0 = Type.mapMerge(c0, Type.map([[c1, x0], [c2, x1]]));\n"
    end

    test "put_map_exact checks each key in term order, then updates" do
      assert compile([
               {:put_map_exact, {:f, 0}, {:x, 0}, {:x, 0}, 1,
                {:list, [{:atom, :a}, {:integer, 1}, {:atom, :b}, {:integer, 2}]}}
             ]) =~
               ~s/\nif (!Type.mapHas(x0, c0)) {\nErlang["error\/1"](Type.tuple([c1, c0]));\n}\n/ <>
                 ~s/if (!Type.mapHas(x0, c2)) {\nErlang["error\/1"](Type.tuple([c1, c2]));\n}\n/ <>
                 "x0 = Type.mapMerge(x0, Type.map([[c0, c3], [c2, c4]]));\n"
    end

    test "put_map_exact checks an integer key before a float key, then updates in instruction order" do
      js =
        compile([
          {:put_map_exact, {:f, 3}, {:x, 0}, {:x, 0}, 1,
           {:list, [{:float, 42.0}, {:x, 1}, {:integer, 42}, {:x, 2}]}}
        ])

      assert js =~ "\nconst c0 = 42, c1 = Type.float(42.0);\n"

      assert js =~
               "\nif (!Type.mapHas(x0, c0)) {label = 3; continue body;}\n" <>
                 "if (!Type.mapHas(x0, c1)) {label = 3; continue body;}\n" <>
                 "x0 = Type.mapMerge(x0, Type.map([[c1, x1], [c0, x2]]));\n"
    end

    test "put_map_exact checks a nil key as an empty list" do
      js =
        compile([
          {:put_map_exact, {:f, 3}, {:x, 0}, {:x, 0}, 1,
           {:list, [nil, {:x, 1}, {:literal, {1}}, {:x, 2}]}}
        ])

      assert js =~ "\nconst c0 = Type.tuple([1]), c1 = Type.list([]);\n"

      assert js =~
               "\nif (!Type.mapHas(x0, c0)) {label = 3; continue body;}\n" <>
                 "if (!Type.mapHas(x0, c1)) {label = 3; continue body;}\n" <>
                 "x0 = Type.mapMerge(x0, Type.map([[c1, x1], [c0, x2]]));\n"
    end

    test "put_map_exact with a register key among others checks the keys in instruction order" do
      js =
        compile([
          {:put_map_exact, {:f, 3}, {:x, 0}, {:x, 0}, 1,
           {:list, [{:float, 42.0}, {:x, 1}, {:x, 3}, {:x, 2}, {:integer, 42}, {:x, 4}]}}
        ])

      assert js =~ "\nconst c0 = Type.float(42.0), c1 = 42;\n"

      assert js =~
               "\nif (!Type.mapHas(x0, c0)) {label = 3; continue body;}\n" <>
                 "if (!Type.mapHas(x0, x3)) {label = 3; continue body;}\n" <>
                 "if (!Type.mapHas(x0, c1)) {label = 3; continue body;}\n" <>
                 "x0 = Type.mapMerge(x0, Type.map([[c0, x1], [x3, x2], [c1, x4]]));\n"
    end

    test "put_map_exact with one key" do
      js =
        compile([
          {:put_map_exact, {:f, 0}, {:x, 0}, {:x, 1}, 1, {:list, [{:atom, :a}, {:x, 0}]}}
        ])

      assert js =~ ~s/\nconst c0 = Type.atom("a"), c1 = Type.atom("badkey");\n/

      assert js =~
               ~s/\nif (!Type.mapHas(x0, c0)) {\nErlang["error\/1"](Type.tuple([c1, c0]));\n}\n/ <>
                 "x1 = Type.mapPut(x0, c0, x0);\n"
    end

    test "put_map_exact writes the location before the badkey raise when it is set" do
      assert compile(
               [{:put_map_exact, {:f, 0}, {:x, 0}, {:x, 0}, 1, {:list, [{:atom, :a}, {:x, 0}]}}],
               1,
               {~c"m.erl", 4}
             ) =~
               ~s/\nif (!Type.mapHas(x0, c0)) {\nInterpreter.setFrameLocation("m.erl", 4);\n/ <>
                 ~s/Erlang["error\/1"](Type.tuple([c1, c0]));\n}\n/
    end

    test "put_map_exact with a fail label jumps there on a missing key" do
      assert compile([
               {:put_map_exact, {:f, 3}, {:x, 0}, {:x, 0}, 1,
                {:list, [{:atom, :a}, {:integer, 1}, {:atom, :b}, {:integer, 2}]}}
             ]) =~
               "\nif (!Type.mapHas(x0, c0)) {label = 3; continue body;}\n" <>
                 "if (!Type.mapHas(x0, c1)) {label = 3; continue body;}\n" <>
                 "x0 = Type.mapMerge(x0, Type.map([[c0, c2], [c1, c3]]));\n"
    end

    test "get_map_elements with one key" do
      assert compile([
               {:get_map_elements, {:f, 3}, {:tr, {:x, 0}, :any}, {:list, [{:atom, :a}, {:x, 1}]}}
             ]) =~
               "\n{\nconst v0 = Type.mapGet(x0, c0);\n" <>
                 "if (v0 === undefined) {label = 3; continue body;}\nx1 = v0;\n}\n"
    end

    # As in OTP's own code for #{a := V, b := W}.
    test "get_map_elements with several keys reads all values before writing the source register" do
      assert compile([
               {:get_map_elements, {:f, 3}, {:x, 0},
                {:list, [{:atom, :b}, {:x, 0}, {:atom, :a}, {:x, 1}]}}
             ]) =~
               "\n{\nconst v0 = Type.mapGet(x0, c0);\n" <>
                 "if (v0 === undefined) {label = 3; continue body;}\n" <>
                 "const v1 = Type.mapGet(x0, c1);\n" <>
                 "if (v1 === undefined) {label = 3; continue body;}\n" <>
                 "x0 = v0;\nx1 = v1;\n}\n"
    end

    test "get_map_elements with the fail label at the func_info label raises function_clause" do
      assert compile([{:get_map_elements, {:f, 1}, {:x, 0}, {:list, [{:atom, :a}, {:x, 1}]}}]) =~
               "\nif (v0 === undefined) " <>
                 ~s/return Interpreter.raiseFunctionClause(m, "f", [x0]);\n/
    end

    test "has_map_fields with one key" do
      assert compile([{:test, :has_map_fields, {:f, 3}, {:x, 0}, {:list, [{:atom, :a}]}}]) =~
               "\nif (!Type.mapHas(x0, c0)) {label = 3; continue body;}\n"
    end

    test "has_map_fields with several keys" do
      assert compile([
               {:test, :has_map_fields, {:f, 3}, {:x, 0}, {:list, [{:atom, :a}, {:atom, :b}]}}
             ]) =~
               "\nif (!(Type.mapHas(x0, c0) && Type.mapHas(x0, c1))) {label = 3; continue body;}\n"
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

    # OTP 29's compiler doesn't emit set_tuple_element, so the code is written by hand, in the
    # shape OTP 28 emits for T1 = setelement(3, setelement(2, T, A), B): the setelement/3 result
    # is moved to y1 before set_tuple_element changes it through x0. f returns
    # {x0, y1, the tuple passed in}.
    test "set_tuple_element", %{tmp_dir: tmp_dir} do
      body = [
        {:allocate, 2, 1},
        {:move, {:x, 0}, {:y, 0}},
        {:move, {:x, 0}, {:x, 1}},
        {:move, {:integer, 1}, {:x, 0}},
        {:move, {:atom, :a}, {:x, 2}},
        {:call_ext, 3, {:extfunc, :erlang, :setelement, 3}},
        {:move, {:x, 0}, {:y, 1}},
        {:set_tuple_element, {:atom, :b}, {:x, 0}, 1},
        {:put_tuple2, {:x, 0}, {:list, [{:x, 0}, {:y, 1}, {:y, 0}]}},
        {:deallocate, 2},
        :return
      ]

      beam_file =
        beam_file(:collections_test_set, [
          %{name: :f, arity: 1, entry: 2, fail: 1, location: nil, body: body}
        ])

      assert run_js(beam_file, [{:f, [{:x, :y, :z}]}], tmp_dir) == [
               {:ok, {{:a, :b, :z}, {:a, :b, :z}, {:x, :y, :z}}}
             ]
    end

    test "map build", %{tmp_dir: tmp_dir} do
      source = ~S"""
      -module(collections_test_map_build).
      -export([b/2]).
      b(X, Y) -> #{a => X, b => Y}.
      """

      assert_keys(compile_erlang(source), [:put_map_assoc])
      assert_runs_like_beam(source, [{:b, [1, 2]}, {:b, [%{}, [1]]}], tmp_dir)
    end

    test "map updates", %{tmp_dir: tmp_dir} do
      source = ~S"""
      -module(collections_test_map_update).
      -export([a1/1, a2/1, e1/1, e2/1]).
      a1(M) -> M#{a => 1}.
      a2(M) -> M#{a => 1, b => 2}.
      e1(M) -> M#{a := 1}.
      e2(M) -> M#{a := 1, b := 2}.
      """

      assert_keys(compile_erlang(source), [:put_map_assoc, :put_map_exact])

      assert_runs_like_beam(
        source,
        [
          {:a1, [%{}]},
          {:a1, [%{a: 0, c: 3}]},
          {:a2, [%{b: 0}]},
          {:a2, [%{a: 0, b: 0, c: 0}]},
          {:e1, [%{a: 0}]},
          {:e1, [%{a: 0, b: 0}]},
          {:e2, [%{a: 0, b: 0}]},
          {:e2, [%{a: 0, b: 0, c: 0}]}
        ],
        tmp_dir
      )
    end

    test "map updates of a non-map raise badmap", %{tmp_dir: tmp_dir} do
      source = ~S"""
      -module(collections_test_badmap).
      -export([a/1, e/1]).
      a(M) -> M#{a => 1}.
      e(M) -> M#{a := 1}.
      """

      binary = compile_erlang(source)
      calls = [{:a, [:x]}, {:e, [[1]]}]

      assert run_beam(binary, calls) == [
               {:error, :error, {:badmap, :x}},
               {:error, :error, {:badmap, [1]}}
             ]

      assert run_js(binary, calls, tmp_dir) == run_beam(binary, calls)
    end

    # The BEAM reports the first missing key in its internal key order, which the client can't
    # match when several atom keys, or keys with atoms in them, are missing.
    test "exact map updates with a missing key raise badkey", %{tmp_dir: tmp_dir} do
      source = ~S"""
      -module(collections_test_badkey).
      -export([a/1, f/1, i/1]).
      a(M) -> M#{name := 1, age := 2}.
      f(M) -> M#{42.0 := a, 42 := b}.
      i(M) -> M#{2 := a, 1 := b}.
      """

      binary = compile_erlang(source)

      calls = [
        {:a, [%{age: 0}]},
        {:a, [%{name: 0}]},
        {:f, [%{}]},
        {:f, [%{42 => :x}]},
        {:i, [%{}]},
        {:i, [%{1 => :x}]}
      ]

      # Strict, since 42 == 42.0.
      assert run_beam(binary, calls) === [
               {:error, :error, {:badkey, :name}},
               {:error, :error, {:badkey, :age}},
               {:error, :error, {:badkey, 42}},
               {:error, :error, {:badkey, 42.0}},
               {:error, :error, {:badkey, 1}},
               {:error, :error, {:badkey, 2}}
             ]

      assert run_js(binary, calls, tmp_dir) === run_beam(binary, calls)
    end

    test "exact map update in a guard", %{tmp_dir: tmp_dir} do
      source = ~S"""
      -module(collections_test_guard_update).
      -export([g/1]).
      g(M) when (M#{a := 1}) =:= #{a => 1} -> yes; g(_) -> no.
      """

      binary = compile_erlang(source)

      assert Enum.any?(
               bodies(binary).g,
               &match?(
                 {:put_map_exact, {:f, label}, _src, _dst, _live, _pairs} when label > 0,
                 &1
               )
             )

      assert_runs_like_beam(
        source,
        [{:g, [%{a: 0}]}, {:g, [%{b: 1}]}, {:g, [%{a: 0, b: 1}]}, {:g, [:x]}],
        tmp_dir
      )
    end

    test "map match", %{tmp_dir: tmp_dir} do
      source = ~S"""
      -module(collections_test_map_match).
      -export([m/1, k/1]).
      m(#{a := V, b := W}) -> {V, W}; m(_) -> none.
      k(#{a := _}) -> yes; k(_) -> no.
      """

      assert_keys(compile_erlang(source), [:get_map_elements, {:test, :has_map_fields}])

      assert_runs_like_beam(
        source,
        [
          {:m, [%{a: 1, b: 2}]},
          {:m, [%{a: 1, b: 2, c: 3}]},
          {:m, [%{a: 1}]},
          {:m, [:x]},
          {:k, [%{a: 1}]},
          {:k, [%{b: 1}]},
          {:k, [[]]}
        ],
        tmp_dir
      )
    end

    test "map match keys by exact term", %{tmp_dir: tmp_dir} do
      source = ~S"""
      -module(collections_test_map_exact_key).
      -export([i/1]).
      i(#{1 := V}) -> V; i(_) -> none.
      """

      assert_keys(compile_erlang(source), [:get_map_elements])
      assert_runs_like_beam(source, [{:i, [%{1 => :x}]}, {:i, [%{1.0 => :x}]}], tmp_dir)
    end
  end
end
