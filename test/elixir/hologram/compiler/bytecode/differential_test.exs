defmodule Hologram.Compiler.Bytecode.DifferentialTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  require Hologram.NativeRecord

  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.CallGraph
  alias Hologram.NativeRecord
  alias Hologram.Test.BytecodeRunner
  alias Hologram.Test.FilesFixture
  alias Hologram.Test.MadeFun
  alias Hologram.UI.Link

  @moduletag :tmp_dir

  @clock_units [:native, :perf_counter]

  # Each module's :skipped list names the exported functions the run may skip, one per line and
  # sorted, so that a PR making a function compile removes its line. A function is skipped too when
  # no call passes, like one whose every call reaches a function the client lacks, or when the only
  # passing calls raise while others reach such a function. C functions are always skipped and never
  # listed. Each comment names everything the function waits on.

  # Each mode of :lists has its own test, since one test of them all can run past ExUnit's timeout on
  # a slow machine.

  test ":lists", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(:lists, tmp_dir, args: lists_args())
  end

  test ":lists as pausable code", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(:lists, tmp_dir, args: lists_args(), pausable: :listed)
  end

  test ":lists as pausable code without stacktraces", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(:lists, tmp_dir,
      args: lists_args(),
      pausable: :listed,
      stacktraces?: false
    )
  end

  test ":lists functions that call callbacks", %{tmp_dir: tmp_dir} do
    many = Enum.to_list(1..60)
    mixed = [3, 1, 2.0, :b, "x", {1}, 2, [], 1.0, :a, [1], 3]

    lists = [[], [1], [2, 1], many, mixed]

    sort_lists =
      lists ++ [Enum.reverse(many), List.duplicate(1, 60), scrambled(60), [2, 2.0, 2, 1]]

    calls =
      for(
        function <- [:filter, :flatmap, :map, :mapfoldl],
        list <- lists ++ [[1, 2 | 3], :abc],
        do: {function, [list]}
      ) ++
        for(
          order <- [:ascending, :descending, :strict, :always, :never, :inconsistent, :by_parity],
          list <- sort_lists,
          do: {:sort, [order, list]}
        ) ++
        for(list <- [[1 | 2], [1, 2 | 3], [1, 2, 3 | 4], :abc], do: {:sort, [:ascending, list]}) ++
        for(
          function <- [:filter, :flatmap, :map, :mapfoldl, :sort, :sort_arity],
          list <- [[], [1, 2]],
          do: {:bad_fun, [function, list]}
        ) ++
        [
          bad_result: [:filter, [1, 2]],
          bad_result: [:flatmap, [1, 2]],
          bad_result: [:mapfoldl, [1, 2]],
          bad_result: [:sort, [1, 2]],
          bad_result: [:sort, [1, 2 | 3]]
        ]

    BytecodeRunner.assert_runs_like_beam(lists_callbacks_source(), calls, tmp_dir,
      other_modules: [object_code(:lists)]
    )
  end

  # As plain functions, all but sort/2 run out of the JS stack here, so only the pausable ones run.
  test ":lists functions that call callbacks, on 50,000 items", %{tmp_dir: tmp_dir} do
    assert_pausable_code_runs_like_beam(
      lists_callbacks_source(),
      long_lists_callbacks_calls(),
      [:lists],
      tmp_dir
    )
  end

  # As a plain function, foldr/3 runs out of the JS stack here, so only the pausable one runs.
  test ":lists.foldr/3 with a callback that waits, on 50,000 items", %{tmp_dir: tmp_dir} do
    source = """
    -module(lists_foldr).
    -export([bad_fun/1, foldr/1]).

    foldr(List) ->
        lists:foldr(fun(X, {Count, Acc}) -> wait(X), {Count + 1, [{X, Count} | Acc]} end, {0, []}, List).

    bad_fun(List) -> lists:foldr(fun(X) -> X end, 0, List).

    wait(X) when is_integer(X), X rem 5000 =:= 0 -> receive never -> ok after 1 -> ok end;
    wait(_X) -> ok.
    """

    calls = [
      foldr: [Enum.to_list(1..50_000)],
      foldr: [[]],
      foldr: [[1, 5_000 | 3]],
      foldr: [:abc],
      bad_fun: [[1, 2]]
    ]

    assert_pausable_code_runs_like_beam(source, calls, [:lists], tmp_dir)
  end

  test ":lists functions that call callbacks that wait, on 50,000 items", %{tmp_dir: tmp_dir} do
    assert_waiting_code_runs_like_beam(
      lists_callbacks_source(),
      long_lists_callbacks_calls(),
      [:lists],
      tmp_dir
    )
  end

  # As plain functions, all but keysort/2 on sorted pairs run out of the JS stack here, so only the
  # pausable ones run.
  test ":lists functions that recurse for each element, on 50,000 items", %{tmp_dir: tmp_dir} do
    source = """
    -module(lists_recursive).
    -export([flatten/1, flatten/2, flatten_nested/2, flatten_nested/3, keydelete/2, keyreplace/2,
             keysort/1, keystore/2]).

    flatten(List) -> lists:flatten(List).
    flatten(List, Tail) -> lists:flatten(List, Tail).
    flatten_nested(Depth, Leaf) -> lists:flatten(nested(Depth, Leaf)).
    flatten_nested(Depth, Leaf, Tail) -> lists:flatten(nested(Depth, Leaf), Tail).
    keydelete(Key, Pairs) -> lists:keydelete(Key, 1, Pairs).
    keyreplace(Key, Pairs) -> lists:keyreplace(Key, 1, Pairs, {new, Key}).
    keysort(Pairs) -> lists:keysort(1, Pairs).
    keystore(Key, Pairs) -> lists:keystore(Key, 1, Pairs, {new, Key}).

    nested(Depth, Leaf) -> lists:foldl(fun(X, Acc) -> [X, Acc, -X] end, Leaf, lists:seq(1, Depth)).
    """

    count = 50_000
    pairs = Enum.map(1..count, &{&1, -&1})

    # 7919 is coprime with the count, so each key comes up once, in a mixed order that's the same in
    # each run.
    shuffled_pairs = Enum.map(1..count, &{rem(&1 * 7919, count), &1})

    calls =
      [
        flatten: [pairs],
        flatten: [pairs, [:a, [:b]]],
        flatten_nested: [count, []],
        flatten_nested: [count, [1 | 2]],
        flatten_nested: [count, [], [:a, [:b]]],
        keysort: [pairs],
        keysort: [shuffled_pairs]
      ] ++
        for(
          function <- [:keydelete, :keyreplace, :keystore],
          key <- [count, :missing],
          do: {function, [key, pairs]}
        )

    assert_pausable_code_runs_like_beam(source, calls, [:lists], tmp_dir)
  end

  # The other tests compare only the frame that raised.
  test ":lists.flatten/1 on an improper list gives the frames of the BEAM", %{tmp_dir: tmp_dir} do
    source = """
    -module(lists_flatten_frames).
    -export([frames/1]).

    frames(List) ->
        try lists:flatten(List)
        catch error:function_clause:Stacktrace ->
            [{Function, ArityOrArgs} || {lists, Function, ArityOrArgs, _} <- Stacktrace]
        end.
    """

    binary = BytecodeRunner.compile_erlang(source)
    calls = [frames: [[1 | 2]], frames: [[1, [2, 3 | 4]]], frames: [[[1 | 2], 3 | 4]]]
    beam_results = BytecodeRunner.run_beam(binary, calls)

    assert hd(beam_results) == {:ok, [do_flatten: [2, []], do_flatten: 2]}

    for pausable <- [nil, :listed] do
      js_results =
        BytecodeRunner.run_js(binary, calls, tmp_dir,
          other_modules: [object_code(:lists)],
          pausable: pausable,
          stacktraces: true
        )

      assert js_results == beam_results
    end
  end

  test ":binary.replace/4, :maps.map/2 and :sets.filter/2", %{tmp_dir: tmp_dir} do
    many = Enum.to_list(1..60)

    collection_calls =
      for(
        list <- [[], [1], many],
        version <- [1, 2],
        do: {:filter, [version, list]}
      ) ++
        for(list <- [[], [1], many], do: {:map, [Map.new(list, &{&1, -&1})]}) ++
        for(
          function <- [:not_a_fun, :wrong_arity, :bad_result, :raises],
          version <- [1, 2],
          list <- [[], [1, 2]],
          do: {:bad_filter, [function, version, list]}
        ) ++
        for(term <- [:abc, %{}, {}], do: {:filter_term, [term]}) ++
        for(
          function <- [:not_a_fun, :wrong_arity, :raises],
          map <- [%{}, %{1 => 2}, :abc],
          do: {:bad_map, [function, map]}
        )

    replace_calls =
      for(
        subject <- ["", "b", "abc", String.duplicate("ab", 60)],
        options <- [
          [],
          [:global],
          [scope: {1, -1}],
          [:global, scope: {0, 0}],
          [:global, scope: {1, 1}],
          [scope: {-1, 5}],
          [:global, scope: {-1, 5}],
          [scope: {4, 8}],
          [:global, scope: {4, 8}],
          [:global, insert_replaced: 1],
          [:global, :bad]
        ],
        function <- [:replace, :replace_compiled],
        do: {function, [subject, options]}
      ) ++
        for(
          class <- [:error, :exit, :throw],
          reason <- [:badopt, :badarg, :my_reason],
          options <- [[], [:global]],
          do: {:replace_raising, [class, reason, options]}
        ) ++
        for(result <- ["x", :abc, 5, <<5::3>>, ["x"]], do: {:replaced_matches, [result]})

    BytecodeRunner.assert_runs_like_beam(
      callbacks_source(),
      collection_calls ++ replace_calls,
      tmp_dir,
      other_modules: Enum.map(callbacks_modules(), &object_code/1)
    )
  end

  test ":binary.replace/4, :maps.map/2 and :sets.filter/2, on 50,000 items", %{tmp_dir: tmp_dir} do
    assert_pausable_code_runs_like_beam(
      callbacks_source(),
      long_callbacks_calls(),
      callbacks_modules(),
      tmp_dir
    )
  end

  test ":binary.replace/4, :maps.map/2 and :sets.filter/2 with callbacks that wait, on 50,000 items",
       %{tmp_dir: tmp_dir} do
    assert_waiting_code_runs_like_beam(
      callbacks_source(),
      long_callbacks_calls(),
      callbacks_modules(),
      tmp_dir
    )
  end

  test ":binary.replace/4, :maps.map/2 and :sets.filter/2 with callbacks that fail after a wait",
       %{tmp_dir: tmp_dir} do
    calls =
      [{:failing, [:map_broken_iterator, {:result, 1}]}] ++
        for(
          function <- [:filter, :map, :replace],
          class <- [:error, :exit, :throw],
          reason <- [:badopt, :my_reason],
          do: {:failing, [function, {class, reason}]}
        ) ++
        for(
          function <- [:filter, :replace],
          result <- [:maybe_not, 5, ["x" | :y]],
          do: {:failing, [function, {:result, result}]}
        )

    assert_waiting_code_runs_like_beam(callbacks_source(), calls, callbacks_modules(), tmp_dir)
  end

  test ":ordsets", %{tmp_dir: tmp_dir} do
    assert_runs_like_beam_in_both_modes(:ordsets, tmp_dir, other_modules: [:lists])
  end

  test ":orddict", %{tmp_dir: tmp_dir} do
    assert_runs_like_beam_in_both_modes(:orddict, tmp_dir,
      args: orddict_args(),
      other_modules: [:lists]
    )
  end

  test ":proplists", %{tmp_dir: tmp_dir} do
    assert_runs_like_beam_in_both_modes(:proplists, tmp_dir,
      other_modules: [:lists, :maps],
      skipped: [
        # every call reaches sets:new/0, which this test's runtime doesn't load
        get_keys: 1
      ]
    )
  end

  # The comprehension over a version 2 set in filter/2 and map/2 calls erts_internal:mc_iterator/1.
  test ":sets", %{tmp_dir: tmp_dir} do
    assert_runs_like_beam_in_both_modes(:sets, tmp_dir,
      args: sets_args(),
      other_modules: [:erts_internal, :lists, :maps, :proplists]
    )
  end

  test ":maps", %{tmp_dir: tmp_dir} do
    assert_runs_like_beam_in_both_modes(:maps, tmp_dir,
      args: maps_args(),
      other_modules: [:lists]
    )
  end

  # Walks the iterators to the end, which the :maps test doesn't do, since it calls each function on its
  # own. The BEAM gives 150 entries in more than one batch.
  test "ordered map iterators", %{tmp_dir: tmp_dir} do
    source = """
    -module(ordered_map_iterators).
    -export([walk/2, walk_by_fun/1]).

    walk(Map, Order) -> entries(maps:next(maps:iterator(Map, Order))).

    walk_by_fun(Map) -> walk(Map, fun(A, B) -> {A rem 10, A} =< {B rem 10, B} end).

    entries({Key, Value, Iterator}) -> [{Key, Value} | entries(maps:next(Iterator))];
    entries(none) -> [].
    """

    maps = [%{}, %{3 => :c, 1 => :a, 12 => :b}, Map.new(1..150, &{&1, -&1})]

    calls =
      for(map <- maps, order <- [:ordered, :reversed], do: {:walk, [map, order]}) ++
        for(map <- maps, do: {:walk_by_fun, [map]})

    other_modules =
      Enum.map([:lists, :maps], fn module ->
        {^module, binary, _path} = :code.get_object_code(module)
        binary
      end)

    BytecodeRunner.assert_runs_like_beam(source, calls, tmp_dir, other_modules: other_modules)
  end

  # ets:foldl/3 and ets:foldr/3 have no ports, OTP writes them in Erlang over the other functions.
  #
  # fold_raising/1: the table is no longer fixed after the raise, so the deleted key has no next one.
  test "folds over ETS tables", %{tmp_dir: tmp_dir} do
    source = """
    -module(ets_folds).
    -export([fold/3, fold_deleting/2, fold_missing/1, fold_named/1, fold_raising/1]).

    fold(Fold, Type, Objects) -> in_walk_order(Type, collect(Fold, table(Type, Objects))).

    fold_deleting(Fold, Type) ->
        Table = table(Type, [{N, N * 2} || N <- lists:seq(1, 100)]),
        Fun = fun({Key, _} = Object, Acc) -> ets:delete(Table, Key), [Object | Acc] end,
        {in_walk_order(Type, ets:Fold(Fun, [], Table)), ets:first(Table)}.

    fold_missing(Fold) -> collect(Fold, ets_folds_missing).

    fold_named(Fold) ->
        ets:new(ets_folds_named, [named_table, ordered_set]),
        ets:insert(ets_folds_named, [{2, b}, {1, a}]),
        collect(Fold, ets_folds_named).

    fold_raising(Fold) ->
        Table = table(set, [{1, a}]),
        Raised = (catch ets:Fold(fun(_, _) -> ets:delete(Table, 1), throw(stop) end, [], Table)),
        {Raised, try ets:next(Table, 1) catch error:Reason -> Reason end}.

    collect(Fold, Table) -> ets:Fold(fun(Object, Acc) -> [Object | Acc] end, [], Table).

    in_walk_order(ordered_set, Objects) -> Objects;
    in_walk_order(_, Objects) -> lists:sort(Objects).

    table(Type, Objects) ->
        Table = ets:new(ets_folds, [Type]),
        ets:insert(Table, Objects),
        Table.
    """

    folds = [:foldl, :foldr]
    types = [:set, :ordered_set, :bag, :duplicate_bag]

    objects = [
      [],
      [{2, :b}, {1, :a}, {2, :c}, {1.0, :d}, {2, :b}, {:x, "y"}],
      Enum.map(1..150, &{&1, -&1})
    ]

    calls =
      for(
        fold <- folds,
        type <- types,
        table_objects <- objects,
        do: {:fold, [fold, type, table_objects]}
      ) ++
        for(fold <- folds, type <- types, do: {:fold_deleting, [fold, type]}) ++
        for(
          function <- [:fold_missing, :fold_named, :fold_raising],
          fold <- folds,
          do: {function, [fold]}
        )

    other_modules =
      Enum.map([:ets, :lists], fn module ->
        {^module, binary, _path} = :code.get_object_code(module)
        binary
      end)

    BytecodeRunner.assert_runs_like_beam(source, calls, tmp_dir,
      other_modules: other_modules,
      ported: [{:ets, :all, 0}]
    )
  end

  # ets:repair_continuation/2 has no port, OTP writes it in Erlang over ets:is_compiled_ms/1 and
  # ets:match_spec_compile/1.
  #
  # The functions repair with another spec than the one of the select, so the results show which of
  # the two the continuation has.
  test "repairs ETS continuations", %{tmp_dir: tmp_dir} do
    source = """
    -module(ets_continuations).
    -export([repair/2, repair_copy/2, repair_dead/2, repair_live/2]).

    repair(Continuation, Spec) -> ets:repair_continuation(Continuation, Spec).

    repair_copy(Type, Objects) ->
        {Batch, Continuation} = first_batch(Type, Objects),
        Copy = binary_to_term(term_to_binary(Continuation)),
        Repaired = ets:repair_continuation(Copy, other_spec()),
        {Repaired =:= Continuation, in_walk_order(Type, Batch ++ rest(Repaired))}.

    repair_dead(Type, Objects) ->
        {Batch, Continuation} = first_batch(Type, Objects),
        Index = spec_index(Continuation),
        Dead = setelement(Index, Continuation, make_ref()),
        Repaired = ets:repair_continuation(Dead, other_spec()),
        Spec = element(Index, Repaired),
        IsRestKept = setelement(Index, Repaired, none) =:= setelement(Index, Continuation, none),
        Results = in_walk_order(Type, Batch ++ rest(Repaired)),
        {ets:is_compiled_ms(element(Index, Dead)), ets:is_compiled_ms(Spec), IsRestKept, Results}.

    repair_live(Type, Objects) ->
        {Batch, Continuation} = first_batch(Type, Objects),
        Repaired = ets:repair_continuation(Continuation, other_spec()),
        {Repaired =:= Continuation, in_walk_order(Type, Batch ++ rest(Repaired))}.

    first_batch(Type, Objects) ->
        Table = ets:new(ets_continuations, [Type]),
        ets:insert(Table, Objects),
        ets:select(Table, [{{'$1', '$2'}, [], ['$2']}], 1).

    other_spec() -> [{{'$1', '$2'}, [], [{{other, '$2'}}]}].

    spec_index(Continuation) when tuple_size(Continuation) =:= 8 -> 5;
    spec_index(Continuation) when tuple_size(Continuation) =:= 6 -> 4.

    rest('$end_of_table') -> [];
    rest(Continuation) ->
        case ets:select(Continuation) of
            {Batch, Next} -> Batch ++ rest(Next);
            '$end_of_table' -> []
        end.

    in_walk_order(ordered_set, Results) -> Results;
    in_walk_order(_Type, Results) -> lists:sort(Results).
    """

    # Which object a set or a bag starts with isn't the same on both sides, so all values of the set
    # are equal, and the bags have one key, whose objects come in the same order.
    objects = %{
      set: [{1, :a}, {2, :a}, {3, :a}],
      ordered_set: [{1, :a}, {2, :b}, {3, :c}],
      bag: [{1, :a}, {1, :b}, {1, :c}],
      duplicate_bag: [{1, :a}, {1, :b}, {1, :b}]
    }

    walk_calls =
      for function <- [:repair_copy, :repair_dead, :repair_live],
          {type, type_objects} <- objects,
          do: {function, [type, type_objects]}

    spec = [{:_, [], [:"$_"]}]

    bad_continuations = [
      :a,
      [],
      {},
      {:t, 0, 1, :a, []},
      {:t, :a, 1, :a, [], 0},
      {:t, 0, :a, :a, [], 0},
      {:t, 0, 1, :a, :a, 0},
      {:t, 0, 1, :a, [], :a},
      {:t, 0, 1, :a, [], 0, 0},
      {:t, 1, [], :a, :a, [], 0, 0},
      {:t, 1, [], 1, :a, :a, 0, 0},
      {:t, 1, [], 1, :a, [], :a, 0},
      {:t, 1, [], 1, :a, [], 0, :a}
    ]

    repair_calls =
      for(continuation <- bad_continuations, do: {:repair, [continuation, spec]}) ++
        [
          {:repair, [:"$end_of_table", spec]},
          {:repair, [:"$end_of_table", :a]},
          {:repair, [{:t, 0, 1, :a, [], 0}, :a]},
          {:repair, [{:t, 1, [], 1, :a, [], 0, 0}, :a]}
        ]

    other_modules =
      Enum.map([:ets, :lists], fn module ->
        {^module, binary, _path} = :code.get_object_code(module)
        binary
      end)

    BytecodeRunner.assert_runs_like_beam(source, walk_calls ++ repair_calls, tmp_dir,
      other_modules: other_modules,
      ported: [{:ets, :all, 0}]
    )
  end

  test "deletes objects from ETS tables", %{tmp_dir: tmp_dir} do
    source = """
    -module(ets_deletes).
    -export([delete/3, delete_missing/2]).

    delete(Type, Objects, {Function, Args}) ->
        Table = ets:new(ets_deletes, [Type]),
        ets:insert(Table, Objects),
        Result = apply(ets, Function, [Table | Args]),
        Left = lists:sort(ets:select(Table, [{'_', [], ['$_']}])),
        {Result, ets:info(Table, size), Left}.

    delete_missing(Function, Args) -> apply(ets, Function, [ets_deletes_missing | Args]).
    """

    deletes = [
      delete_all_objects: [],
      match_delete: [:_],
      match_delete: [{2, :b}],
      match_delete: [{:_, :x}],
      select_delete: [[{:_, [], [true]}]],
      select_delete: [[{{:"$1", :"$2"}, [{:>, :"$1", 1}], [{:"/=", :"$2", :c}]}]],
      select_delete: [[]],
      select_delete: [:bad_spec]
    ]

    delete_calls =
      for type <- [:set, :ordered_set, :bag, :duplicate_bag],
          objects <- [[], [{2, :b}, {1, :a}, {2, :c}, {2, :b}]],
          delete <- deletes,
          do: {:delete, [type, objects, delete]}

    missing_calls = for {function, args} <- deletes, do: {:delete_missing, [function, args]}

    calls = delete_calls ++ missing_calls

    {:ets, ets_binary, _path} = :code.get_object_code(:ets)

    BytecodeRunner.assert_runs_like_beam(source, calls, tmp_dir,
      other_modules: [ets_binary],
      ported: [{:ets, :all, 0}]
    )
  end

  # ets:tab2list/1 has no port, OTP writes it in Erlang over ets:match_object/2.
  test "lists the objects of ETS tables", %{tmp_dir: tmp_dir} do
    source = """
    -module(ets_lists).
    -export([list/2, list_missing/0]).

    list(Type, Objects) ->
        Table = ets:new(ets_lists, [Type]),
        ets:insert(Table, Objects),
        in_table_order(Type, ets:tab2list(Table)).

    list_missing() -> ets:tab2list(ets_lists_missing).

    in_table_order(ordered_set, Objects) -> Objects;
    in_table_order(_Type, Objects) -> lists:sort(Objects).
    """

    list_calls =
      for type <- [:set, :ordered_set, :bag, :duplicate_bag],
          objects <- [[], [{2, :b}, {1, :a}, {2, :c}, {2, :b}]],
          do: {:list, [type, objects]}

    calls = [{:list_missing, []} | list_calls]

    {:ets, ets_binary, _path} = :code.get_object_code(:ets)

    BytecodeRunner.assert_runs_like_beam(source, calls, tmp_dir,
      other_modules: [ets_binary],
      ported: [{:ets, :all, 0}]
    )
  end

  # ets:match_spec_run/2 has no port, OTP writes it in Erlang over ets:match_spec_run_r/3.
  test "runs compiled ETS match specs", %{tmp_dir: tmp_dir} do
    source = """
    -module(ets_match_spec_runs).
    -export([run/2, run_copy/2, run_not_compiled/2]).

    run(List, Spec) -> ets:match_spec_run(List, ets:match_spec_compile(Spec)).

    run_copy(List, Spec) ->
        Compiled = ets:match_spec_compile(Spec),
        ets:match_spec_run(List, binary_to_term(term_to_binary(Compiled))).

    run_not_compiled(List, Term) -> ets:match_spec_run(List, Term).
    """

    spec = [{{:"$1", :"$2"}, [{:>, :"$1", 1}], [:"$2"]}, {:"$1", [{:is_atom, :"$1"}], [:"$_"]}]
    lists = [[], [{2, :a}, {1, :b}, :c, {3, :d}, "e"], [{2, :a} | :b], :a]

    calls =
      for(function <- [:run, :run_copy], list <- lists, do: {function, [list, spec]}) ++
        for(list <- lists, term <- [spec, [], :a], do: {:run_not_compiled, [list, term]})

    other_modules =
      Enum.map([:ets, :lists], fn module ->
        {^module, binary, _path} = :code.get_object_code(module)
        binary
      end)

    BytecodeRunner.assert_runs_like_beam(source, calls, tmp_dir,
      other_modules: other_modules,
      ported: [{:ets, :all, 0}]
    )
  end

  # Calls every function a match spec can call, and the special forms and, andalso, andthen, or,
  # orelse and self, with each combination of the terms, in a body, as a guard, and in a guard that is
  # true for any value, so that it fails only when the call does. With three operands, the forms take
  # only booleans and 1.
  #
  # Left out are the names of nodes, which differ by design, and what OTP 28 does in another way than
  # OTP 29: is_integer/3, is_record/3 with an atom as the last argument, and integers of 2^64 and more
  # turned into floats.
  test "function calls and special forms in ETS match specs", %{tmp_dir: tmp_dir} do
    source = """
    -module(ets_match_spec_calls).
    -export([call/2]).

    call(Name, Arity) -> [call_with(Name, Args) || Args <- args(Name, Arity)].

    call_with(Name, Args) ->
        Vars = lists:sublist(['$1', '$2', '$3'], length(Args)),
        Call = list_to_tuple([Name | Vars]),
        Test = fun(Guards, Body) ->
            ets:test_ms(list_to_tuple(Args), [{list_to_tuple(Vars), Guards, [Body]}])
        end,
        {ok, Value} = Test([], Call),
        {ok, IsTrue} = Test([Call], passed),
        {ok, IsCalled} = Test([{'=:=', Call, Call}], passed),
        {[plain(Arg) || Arg <- Args], plain(Value), IsTrue, IsCalled}.

    args(_, 0) -> [[]];
    args(node, 1) -> [[Term] || Term <- terms(), not is_pid(Term)];
    args(is_record, 3) ->
        [[A, B, C] || A <- [{a, 1}, {a}, {}, {1, a}, a, [a]], B <- [a, b, 1], C <- [0, 1, 2, -1, 2.0, 1 bsl 62]];
    args(binary_part, 3) ->
        Numbers = [0, 1, 3, 4, -1, -3, 1.0, a, 1 bsl 62],
        [[A, B, C] || A <- [<<"abc">>, <<>>, <<1, 2:3>>, a], B <- Numbers, C <- Numbers];
    args(_, 1) -> [[Term] || Term <- terms()];
    args(_, 2) -> [[A, B] || A <- terms(), B <- terms()];
    args(_, 3) -> [[A, B, C] || A <- [true, false, 1], B <- [true, false, 1], C <- [true, false, 1]].

    terms() ->
        [0, 1, 2, -3, 70, 1 bsl 62, -(1 bsl 62) - 1, 0.0, -0.0, 1.0, -2.5, 1.0e308, a, true, false,
         [], [1, a], [1 | a], {}, {1, 2}, {0, -1}, {a, b, c}, \#{}, \#{1 => a, 1.0 => b, a => 1},
         <<>>, <<"abc">>, <<1, 2:3>>, self(), fun(X) -> X end].

    plain(Term) when is_pid(Term) -> pid;
    plain(Term) when is_function(Term) -> function;
    plain(Term) -> Term.
    """

    function_calls =
      for {{:ets, :_ms_compile, 1}, {:erlang, name, arity}} <- CallGraph.erlang_mfa_edges(),
          {name, arity} not in [is_integer: 3, node: 0],
          do: {:call, [name, arity]}

    form_calls =
      for name <- [:and, :andalso, :andthen, :or, :orelse],
          arity <- 1..3,
          do: {:call, [name, arity]}

    calls = function_calls ++ form_calls

    other_modules =
      Enum.map([:ets, :lists], fn module ->
        {^module, binary, _path} = :code.get_object_code(module)
        binary
      end)

    BytecodeRunner.assert_runs_like_beam(source, calls, tmp_dir,
      other_modules: other_modules,
      ported: [{:ets, :all, 0}]
    )
  end

  # Only the functions OTP writes in Erlang that replaced hand-written ports run here, and
  # alloc_info/1, alloc_sizes/1, garbage_collect/0,1,2 and suspend_process/1,2, which call one.
  # memory/0,1 give another result on the client, so memory_test.exs runs them. The args are made on the
  # BEAM, so they can't name a process of the client, and garbage_collect/1,2 and suspend_process/1,2 only raise
  # here. receives_test.exs and suspended_processes_test.exs run the calls that succeed.
  # set_cpu_topology/1 isn't here, since its first result depends on the machine, and it changes the
  # BEAM of the other tests. cpu_topology_test.exs runs it.
  test ":erlang", %{tmp_dir: tmp_dir} do
    # The client's clocks tick in nanoseconds. The clocks of some BEAMs tick in another unit, like on
    # Windows, and there a conversion from or to a clock's unit gives another result.
    known_time_units =
      if Enum.all?(@clock_units, &(:erlang.convert_time_unit(1, :second, &1) == 1_000_000_000)) do
        %{}
      else
        %{{:convert_time_unit, 3} => "by design"}
      end

    known =
      Map.merge(known_time_units, %{
        # the BEAM looks only at the low byte of an element, the client at the whole integer
        {:list_to_integer, 1} => "by design",
        # the BEAM looks only at the low byte of an element, the client at the whole integer
        {:list_to_integer, 2} => "by design"
      })

    run =
      assert_module_runs_like_beam(:erlang, tmp_dir,
        args: erlang_args(),
        only: [
          alloc_info: 1,
          alloc_sizes: 1,
          atom_to_binary: 1,
          binary_to_atom: 1,
          binary_to_integer: 1,
          binary_to_integer: 2,
          convert_time_unit: 3,
          format_cpu_topology: 1,
          fun_info: 1,
          garbage_collect: 0,
          garbage_collect: 1,
          garbage_collect: 2,
          list_to_integer: 1,
          list_to_integer: 2,
          localtime_to_universaltime: 1,
          suspend_process: 1,
          suspend_process: 2
        ],
        known: known
      )

    # Only clock units and elements above a byte are known to differ.
    assert Enum.all?(run.known, fn
             {{:convert_time_unit, [_time, from, to]}, beam_result, js_result} ->
               (from in @clock_units or to in @clock_units) and
                 match?({:ok, _integer}, beam_result) and match?({:ok, _integer}, js_result)

             {{:list_to_integer, [list | _base]}, beam_result, js_result} ->
               match?({:ok, _integer}, beam_result) and js_result == {:error, :error, :badarg} and
                 Enum.any?(list, &(&1 > 0xFF))
           end)
  end

  # Only the args listed here run, since whether an atom with a generated name exists depends on what
  # ran in this VM.
  test ":erlang.binary_to_existing_atom/1", %{tmp_dir: tmp_dir} do
    # No atom has the name of a new reference.
    missing_name = inspect(make_ref())

    binaries = ["ok", missing_name, String.duplicate("a", 256), <<1::3>>, :abc | invalid_utf8()]

    assert_module_runs_like_beam(:erlang, tmp_dir,
      args: %{{:binary_to_existing_atom, 1} => Enum.map(binaries, &[&1])},
      calls: 0,
      only: [binary_to_existing_atom: 1]
    )
  end

  # Only the args listed here run, since whether a module has old code depends on what ran in this VM.
  # The calls that succeed need a PID or old code, so they're in code_loading_test.exs.
  test ":erlang.check_process_code/2,3 and :erlang.purge_module/1", %{tmp_dir: tmp_dir} do
    module = :nosuch_hologram

    assert_module_runs_like_beam(:erlang, tmp_dir,
      args: %{
        {:check_process_code, 2} => [[1, module], [:abc, 1]],
        {:check_process_code, 3} => [
          [1, module, []],
          [:abc, 1, [async: 1]],
          [1, module, [:abc]],
          [1, 1, [allow_gc: 1]]
        ],
        {:purge_module, 1} => [[module], [1], ["lists"]]
      },
      calls: 0,
      only: [check_process_code: 2, check_process_code: 3, purge_module: 1]
    )
  end

  # Only the args listed here run, since the others could change the code path or the modules of this
  # VM. The calls that need a loaded module are in code_loading_test.exs.
  test ":code", %{tmp_dir: tmp_dir} do
    module = :nosuch_hologram
    dir = ~c"/nosuch_hologram"
    dir_args = [[dir], [module], [1]]
    dirs_args = [[[dir]], [[]], [1]]
    module_args = [[module], [1], ["lists"]]

    args = %{
      {:add_path, 1} => dir_args,
      {:add_path, 2} => [[dir, :cache], [module, :cache]],
      {:add_patha, 1} => dir_args,
      {:add_patha, 2} => [[dir, :cache], [module, :cache]],
      {:add_paths, 1} => dirs_args,
      {:add_paths, 2} => [[[dir], :cache]],
      {:add_pathsa, 1} => dirs_args,
      {:add_pathsa, 2} => [[[dir], :cache]],
      {:add_pathsz, 1} => dirs_args,
      {:add_pathsz, 2} => [[[dir], :cache]],
      {:add_pathz, 1} => dir_args,
      {:add_pathz, 2} => [[dir, :cache], [module, :cache]],
      {:clear_cache, 0} => [[]],
      {:del_path, 1} => dir_args,
      {:del_paths, 1} => dirs_args,
      {:delete, 1} => module_args,
      {:get_mode, 0} => [[]],
      {:get_object_code, 1} => module_args,
      {:is_loaded, 1} => module_args,
      {:is_sticky, 1} => module_args,
      {:lib_dir, 1} => [[module], [dir], [1]],
      {:lib_dir, 2} => [[module, :ebin], [dir, :ebin], [1, :ebin], [module, 1]],
      {:load_file, 1} => module_args,
      {:objfile_extension, 0} => [[]],
      {:priv_dir, 1} => [[module], [dir], [1]],
      {:purge, 1} => module_args,
      {:replace_path, 2} => [[module, dir], [module, ~c"/other"], [module, [1.5]], [1, dir]],
      {:replace_path, 3} => [[module, dir, :cache], [module, dir, 1]],
      {:set_path, 1} => [[[dir]], [1]],
      {:set_path, 2} => [[[dir], :cache]],
      {:soft_purge, 1} => module_args,
      {:stick_dir, 1} => dir_args,
      {:stick_mod, 1} => module_args,
      {:unstick_dir, 1} => dir_args,
      {:unstick_mod, 1} => module_args,
      {:where_is_file, 1} => [[~c"nosuch_hologram.beam"], [1]],
      {:where_is_file, 2} => [[[], ~c"nosuch_hologram.beam"]],
      {:which, 1} => module_args
    }

    other_modules = [:filename, :init, :lists, :os]
    ported = BytecodeRunner.otp_module_opts([:code | other_modules])[:ported]

    assert_module_runs_like_beam(:code, tmp_dir,
      args: args,
      calls: 0,
      only: Map.keys(args),
      other_modules: other_modules,
      ported: ported
    )
  end

  test ":binary", %{tmp_dir: tmp_dir} do
    assert_runs_like_beam_in_both_modes(:binary, tmp_dir,
      args: binary_args(),
      other_modules: [:lists]
    )
  end

  test ":gb_trees", %{tmp_dir: tmp_dir} do
    assert_runs_like_beam_in_both_modes(:gb_trees, tmp_dir,
      args: gb_trees_args(),
      other_modules: [:lists],
      skipped:
        otp_29_only(
          # every call reaches orddict:from_list/1, which this test's runtime doesn't load
          from_list: 1
        )
    )
  end

  test ":gb_sets", %{tmp_dir: tmp_dir} do
    assert_runs_like_beam_in_both_modes(:gb_sets, tmp_dir,
      args: gb_sets_args(),
      other_modules: [:lists],
      skipped: [
        # every call that doesn't raise reaches ordsets:from_list/1, which this test's runtime
        # doesn't load
        filtermap: 2,
        # every call reaches ordsets:from_list/1, which this test's runtime doesn't load
        from_list: 1,
        # every call that doesn't raise reaches ordsets:from_list/1, which this test's runtime
        # doesn't load
        map: 2
      ]
    )
  end

  test ":prim_eval", %{tmp_dir: tmp_dir} do
    # The match fun of priority/1 sends a priority message when it gets the first ordinary one. The
    # BEAM puts it in the mailbox when the process looks at its messages.
    source = """
    -module(prim_eval_test).
    -export([match/2, priority/1]).
    match(Wanted, Timeout) ->
      self() ! a,
      self() ! b,
      Result = prim_eval:'receive'(fun
        (Message) when Message =:= Wanted; Wanted =:= any -> {got, Message};
        (_) -> nomatch
      end, Timeout),
      {Result, drain()}.
    priority(Wanted) ->
      Alias = alias([priority]),
      self() ! a,
      self() ! b,
      Result = prim_eval:'receive'(fun(Message) ->
        case Message =:= a andalso put(prim_eval_test, sent) of
          undefined ->
            erlang:send(Alias, urgent, [priority]),
            process_info(self(), messages);
          _ ->
            ok
        end,
        case Message of
          Wanted -> {got, Message};
          _ -> nomatch
        end
      end, 0),
      erase(prim_eval_test),
      unalias(Alias),
      {Result, drain()}.
    drain() ->
      receive Message -> [Message | drain()] after 0 -> [] end.
    """

    calls = [
      match: [:any, 0],
      match: [:b, 0],
      match: [:b, :infinity],
      match: [:c, 0],
      match: [:a, :bad],
      priority: [:a],
      priority: [:b],
      priority: [:urgent]
    ]

    BytecodeRunner.assert_runs_like_beam(source, calls, tmp_dir,
      other_modules: [object_code(:prim_eval)]
    )
  end

  test ":queue", %{tmp_dir: tmp_dir} do
    assert_runs_like_beam_in_both_modes(:queue, tmp_dir, other_modules: [:lists])
  end

  # The run compiles uniform/0 and uniform/1 from bytecode too, over their hand ports, so the
  # ports run in the next test.
  test ":rand", %{tmp_dir: tmp_dir} do
    exports = :rand.module_info(:exports) -- [module_info: 0, module_info: 1]
    otp_29? = String.to_integer(System.otp_release()) >= 29

    # each draws from a default seed, which comes from the time and the pid
    default_seeded =
      [
        bytes: 1,
        jump: 0,
        mwc59_seed: 0,
        normal: 0,
        normal: 2,
        uniform: 0,
        uniform: 1,
        uniform_real: 0
      ] ++ if(otp_29?, do: [shuffle: 1], else: [seed: 1, seed_s: 1])

    assert_runs_like_beam_in_both_modes(:rand, tmp_dir,
      # format_jumpconst58/1 prints through io:format/2
      only: exports -- [format_jumpconst58: 1],
      known: Map.new(default_seeded, &{&1, "by design"}),
      other_modules: [:io_lib, :io_lib_format, :lists, :maps],
      # the generator can't make args for these from OTP 29's types, which take a state: the next
      # test covers them
      skipped:
        otp_29_only(
          bytes_s: 2,
          export_seed_s: 1,
          jump: 1,
          normal_s: 1,
          normal_s: 3,
          seed: 1,
          seed_s: 1,
          shuffle_s: 2,
          uniform_real_s: 1,
          uniform_s: 1,
          uniform_s: 2
        )
    )
  end

  # Runs the hand ports of uniform/0 and uniform/1 on a seeded state, which they draw from with the
  # compiled uniform_s/1 and uniform_s/2, and the functions the :rand test can't make args for.
  test ":rand with a seed", %{tmp_dir: tmp_dir} do
    otp_29? = String.to_integer(System.otp_release()) >= 29

    {shuffle_export, shuffle_function, shuffle_s} =
      if otp_29? do
        {
          "shuffle_1/0, ",
          "shuffle_1() -> rand:seed(exsss, 42), rand:shuffle(lists:seq(1, 10)).",
          "{L, S8} = rand:shuffle_s([1, 2, 3, 4, 5], S7),"
        }
      else
        {"", "", "{L, S8} = {[], S7},"}
      end

    # undefined_seed/0: the atom undefined under rand_seed counts as no seed, so both draws come from
    # the default seed and only their type and range can be compared.
    source = """
    -module(rand_with_seed).
    -export([uniform_0/0, uniform_1/0, uniform_real_0/0, normal_0/0, bytes_1/0, #{shuffle_export}
             jump_0/0, export_seed_0/0, seed_1/0, algorithm/1, states/0, uniform_error/1,
             undefined_seed/0]).

    uniform_0() -> rand:seed(exsss, 42), [rand:uniform(), rand:uniform(), rand:uniform()].

    uniform_1() -> rand:seed(exsss, 42), [rand:uniform(100), rand:uniform(1 bsl 70)].

    uniform_real_0() -> rand:seed(exsss, 42), rand:uniform_real().

    normal_0() -> rand:seed(exsss, 42), rand:normal().

    bytes_1() -> rand:seed(exsss, 42), rand:bytes(3).

    #{shuffle_function}

    jump_0() -> rand:seed(exsss, 42), rand:jump(), rand:uniform().

    export_seed_0() -> rand:seed(exsss, 42), _ = rand:uniform(), rand:export_seed().

    seed_1() -> rand:seed(rand:export_seed_s(rand:seed_s(exsss, 5))), rand:uniform(1000).

    algorithm(Alg) -> rand:seed(Alg, 42), {rand:uniform(1000), rand:uniform()}.

    states() ->
        S0 = rand:seed_s(exsss, 7),
        {X, S1} = rand:uniform_s(10, S0),
        {Y, S2} = rand:uniform_s(S1),
        {Z, S3} = rand:uniform_real_s(S2),
        {N, S4} = rand:normal_s(S3),
        {M, S5} = rand:normal_s(10, 2, S4),
        {B, S6} = rand:bytes_s(2, S5),
        S7 = rand:jump(S6),
        #{shuffle_s}
        {[X, Y, Z, N, M, B, L], rand:export_seed_s(S8)}.

    uniform_error(N) -> rand:seed(exsss, 42), rand:uniform(N).

    undefined_seed() ->
        put(rand_seed, undefined),
        X = rand:uniform(),
        Y = rand:uniform(10),
        {is_float(X) andalso X >= 0.0 andalso X < 1.0, is_integer(Y) andalso Y >= 1 andalso Y =< 10}.
    """

    algorithms = [
      :exrop,
      :exs1024s,
      :exro928ss,
      :exsp,
      :exs64,
      :exsplus,
      :exs1024,
      :dummy,
      :default
    ]

    calls =
      [
        uniform_0: [],
        uniform_1: [],
        uniform_real_0: [],
        normal_0: [],
        bytes_1: [],
        jump_0: [],
        export_seed_0: [],
        seed_1: [],
        states: [],
        undefined_seed: []
      ] ++
        if(otp_29?, do: [shuffle_1: []], else: []) ++
        Enum.map(algorithms, &{:algorithm, [&1]}) ++
        Enum.map([0, -5, 5.5, :abc], &{:uniform_error, [&1]})

    other_modules =
      Enum.map([:rand, :lists, :maps], fn module ->
        {^module, binary, _path} = :code.get_object_code(module)
        binary
      end)

    BytecodeRunner.assert_runs_like_beam(source, calls, tmp_dir,
      other_modules: other_modules,
      ported: [{:rand, :uniform, 0}, {:rand, :uniform, 1}]
    )
  end

  test ":crypto", %{tmp_dir: tmp_dir} do
    exports = :crypto.module_info(:exports) -- [module_info: 0, module_info: 1]

    # The run calls each function on the BEAM too. There these would stop or start the app, switch
    # FIPS mode, load engines from drawn paths, or take a drawn number as the size of a key or a count
    # of rounds.
    unsafe =
      Enum.filter(exports, fn {name, _arity} ->
        name in [:enable_fips_mode, :generate_key, :pbkdf2_hmac, :start, :stop] or
          String.contains?(Atom.to_string(name), "engine")
      end)

    # The next test covers the functions that take the name of an algorithm, apart from hash_xof/3,
    # whose algorithms, shake128 and shake256, aren't ported.
    only = (exports -- unsafe) -- [{:hash_xof, 3} | Map.keys(crypto_algorithm_args())]
    line_known = crypto_line_known(hash_final: 1, hash_update: 2)

    runs =
      all_runs_like_beam(:crypto, tmp_dir,
        only: only,
        args: crypto_args(),
        known:
          Map.merge(line_known, %{
            # gives random bytes
            {:rand_plugin_bytes, 2} => "by design",
            # the size of the cache comes from the env of the crypto app, which the client doesn't have
            {:rand_seed_alg, 1} => "by design",
            {:rand_seed_alg, 2} => "by design",
            {:rand_seed_alg_s, 1} => "by design",
            {:rand_seed_alg_s, 2} => "by design",
            # gives random bytes
            {:strong_rand_bytes, 1} => "by design"
          }),
        other_modules: [:crypto_ec_curves, :lists, :maps, :proplists, :rand],
        # The names in the comments are of the NIFs in crypto that aren't ported.
        skipped: [
          # every call that doesn't raise reaches dh_compute_key_nif/3, ecdh_compute_key_nif/3,
          # evp_compute_key_nif/3, srp_host_secret_nif/5 or srp_user_secret_nif/7
          compute_key: 4,
          # takes a state, and waits on aead_cipher_nif/4
          crypto_one_time_aead: 4,
          # every call reaches aead_cipher_nif/7
          crypto_one_time_aead: 6,
          # every call reaches aead_cipher_nif/7
          crypto_one_time_aead: 7,
          # every call reaches aead_cipher_init_nif/4
          crypto_one_time_aead_init: 4,
          # every call reaches decapsulate_key_nif/3
          decapsulate_key: 3,
          # every call reaches cipher_algorithms/0, curve_algorithms/0, hash_algorithms/0,
          # kem_algorithms_nif/0, mac_algorithms/0, pubkey_algorithms/0 and rsa_opts_algorithms/0
          ec_curves: 0,
          # every call reaches encapsulate_key_nif/2
          encapsulate_key: 2,
          # every call that doesn't raise reaches do_exor/2
          exor: 2,
          # every call reaches hash_equals_nif/2
          hash_equals: 2,
          # takes a state, and waits on hash_final_xof_nif/2
          hash_final_xof: 2,
          # every call reaches info_nif/0
          info: 0,
          # every call that doesn't raise reaches mac_nif/4
          mac: 3,
          # every call that doesn't raise reaches mac_nif/4
          mac: 4,
          # every call that doesn't raise reaches mac_nif/4
          macN: 4,
          # every call that doesn't raise reaches mac_nif/4
          macN: 5,
          # takes a state, and waits on mac_final_nif/1
          mac_final: 1,
          # takes a state, and waits on mac_final_nif/1
          mac_finalN: 2,
          # every call that doesn't raise reaches mac_init_nif/3
          mac_init: 2,
          # every call that doesn't raise reaches mac_init_nif/3
          mac_init: 3,
          # takes a state, and waits on mac_update_nif/2
          mac_update: 2,
          # every call reaches mod_exp_nif/4
          mod_pow: 3,
          # every call that doesn't raise reaches pkey_crypt_nif/6
          private_decrypt: 4,
          # every call that doesn't raise reaches pkey_crypt_nif/6
          private_encrypt: 4,
          # every call that doesn't raise reaches privkey_to_pubkey_nif/2
          privkey_to_pubkey: 2,
          # every call that doesn't raise reaches pkey_crypt_nif/6
          public_decrypt: 4,
          # every call that doesn't raise reaches pkey_crypt_nif/6
          public_encrypt: 4,
          # every call reaches strong_rand_range_nif/1
          rand_plugin_next: 1,
          # every call reaches strong_rand_range_nif/1
          rand_plugin_uniform: 1,
          # every call that doesn't raise reaches strong_rand_range_nif/1
          rand_plugin_uniform: 2,
          # every call that doesn't raise reaches rand_seed_nif/1
          rand_seed: 1,
          # every call that doesn't raise reaches rand_uniform_nif/2
          rand_uniform: 2,
          # every call that doesn't raise reaches pkey_sign_heavy_nif/5 or pkey_sign_nif/5
          sign: 4,
          # every call that doesn't raise reaches pkey_sign_heavy_nif/5 or pkey_sign_nif/5
          sign: 5,
          # every call that doesn't raise reaches strong_rand_range_nif/1
          strong_rand_range: 1,
          # every call reaches cipher_algorithms/0, curve_algorithms/0, hash_algorithms/0,
          # kem_algorithms_nif/0, mac_algorithms/0, pubkey_algorithms/0 and rsa_opts_algorithms/0
          supports: 0,
          # every call that doesn't raise reaches cipher_algorithms/0, curve_algorithms/0,
          # hash_algorithms/0, kem_algorithms_nif/0, mac_algorithms/0, pubkey_algorithms/0 or
          # rsa_opts_algorithms/0
          supports: 1,
          # every call that doesn't raise reaches pkey_verify_nif/6
          verify: 5,
          # every call that doesn't raise reaches pkey_verify_nif/6
          verify: 6
        ]
      )

    Enum.each(runs, &assert_only_crypto_lines_differ(&1, line_known))
  end

  # Apart from the :crypto test, since the generator draws the algorithms from the specs, and the
  # ports crash on the many that aren't ported.
  test ":crypto with ported algorithms", %{tmp_dir: tmp_dir} do
    line_known = crypto_line_known(hash: 2, hash_init: 1)

    runs =
      all_runs_like_beam(:crypto, tmp_dir,
        only: Map.keys(crypto_algorithm_args()),
        args: crypto_algorithm_args(),
        calls: 0,
        known: line_known,
        other_modules: [:lists, :maps, :proplists]
      )

    Enum.each(runs, &assert_only_crypto_lines_differ(&1, line_known))
  end

  # Runs whole chains of init, update, final and get_data, whose states the :crypto test can't make,
  # and the errors with the numbers of the args they name, which only this harness compares.
  test ":crypto with states", %{tmp_dir: tmp_dir} do
    # error/2 leaves out the line of the C file, which differs between OTP versions.
    source = """
    -module(crypto_with_states).
    -export([hash_chain/2, hash_branches/0, cipher_chain/4, cipher_chain/5, round_trip/4, error/2,
             state_error/2]).

    hash_chain(Type, Chunks) ->
        crypto:hash_final(hash_update(crypto:hash_init(Type), Chunks)).

    hash_update(State, []) -> State;
    hash_update(State, [Chunk | Rest]) -> hash_update(crypto:hash_update(State, Chunk), Rest).

    hash_branches() ->
        S0 = crypto:hash_init(sha256),
        S1 = crypto:hash_update(S0, <<"ab">>),
        S2 = crypto:hash_update(S1, <<"c">>),
        [crypto:hash_final(S) || S <- [S0, S1, S2, S1]].

    cipher_chain(Cipher, Key, Chunks, Options) ->
        run(crypto:crypto_init(Cipher, Key, Options), Chunks).

    cipher_chain(Cipher, Key, IV, Chunks, Options) ->
        run(crypto:crypto_init(Cipher, Key, IV, Options), Chunks).

    run(State, Chunks) ->
        Before = crypto:crypto_get_data(State),
        Updates = [crypto:crypto_update(State, Chunk) || Chunk <- Chunks],
        Between = crypto:crypto_get_data(State),
        Final = crypto:crypto_final(State),
        {Before, Updates, Between, Final, crypto:crypto_get_data(State)}.

    round_trip(Cipher, Key, Data, Size) ->
        Encrypted = in_chunks(crypto:crypto_init(Cipher, Key, true), Data, Size),
        {Encrypted, in_chunks(crypto:crypto_init(Cipher, Key, false), Encrypted, Size + 2)}.

    in_chunks(State, Data, Size) ->
        {_, Updates, _, Final, _} = run(State, chunks(Data, Size)),
        iolist_to_binary([Updates, Final]).

    chunks(Data, Size) when byte_size(Data) =< Size -> [Data];
    chunks(Data, Size) ->
        <<Chunk:Size/binary, Rest/binary>> = Data,
        [Chunk | chunks(Rest, Size)].

    error(Function, Args) ->
        try apply(crypto, Function, Args) of
            Result -> {ok, Result}
        catch
            error:{Tag, {File, _Line}, Message}:Stacktrace ->
                erlang:raise(error, {Tag, File, Message}, Stacktrace)
        end.

    state_error(padding_none, Key) ->
        State = crypto:crypto_init(aes_128_ecb, Key, [{encrypt, true}, {padding, none}]),
        <<>> = crypto:crypto_update(State, <<"abc">>),
        error(crypto_final, [State]);
    state_error(update_data, Key) ->
        error(crypto_update, [crypto:crypto_init(aes_128_ecb, Key, true), not_iodata]);
    state_error(hash_data, _Key) ->
        error(hash_update, [crypto:hash_init(sha256), not_iodata]).
    """

    key = Base.decode16!("2B7E151628AED2A6ABF7158809CF4F3C")
    iv = Base.decode16!("F0F1F2F3F4F5F6F7F8F9FAFBFCFDFEFF")

    # 48 bytes in chunks that end off the 16 byte block boundary
    data =
      Base.decode16!("6BC1BEE22E409F96E93D7E117393172AAE2D8A571E03AC9C9EB76FAC45AF8E51") <> iv

    <<chunk_1::binary-size(5), chunk_2::binary-size(20), chunk_3::binary>> = data
    chunks = [chunk_1, "", [chunk_2], chunk_3]

    hash_calls =
      Enum.map([:sha224, :sha256, :sha384, :sha512], &{:hash_chain, [&1, chunks]}) ++
        [hash_chain: [:sha256, []], hash_branches: []]

    ciphers = [
      {:aes_128_ecb, :aes_128_ctr, key},
      {:aes_192_ecb, :aes_192_ctr, key <> "12345678"},
      {:aes_256_ecb, :aes_256_ctr, key <> iv}
    ]

    cipher_calls =
      for {ecb, ctr, cipher_key} <- ciphers,
          encrypt? <- [true, false],
          call <- [
            {:cipher_chain, [ecb, cipher_key, chunks, encrypt?]},
            {:cipher_chain, [ctr, cipher_key, iv, chunks, encrypt?]}
          ] do
        call
      end

    calls =
      hash_calls ++
        cipher_calls ++
        [
          # the data doesn't fill the last block
          cipher_chain: [:aes_128_ecb, key, [chunk_1, chunk_2], true],
          cipher_chain: [:aes_128_ecb, key, [chunk_1, chunk_2], [encrypt: false]],
          cipher_chain: [:aes_128_ecb, key, chunks, [encrypt: true, padding: :none]],
          # the alias of a cipher with a key of this size
          cipher_chain: [:aes_ecb, key, chunks, true],
          cipher_chain: [:aes_ctr, key, iv, chunks, []],
          round_trip: [:aes_128_ecb, key, data, 7],
          round_trip: [:aes_256_ecb, key <> iv, data, 17],
          state_error: [:padding_none, key],
          state_error: [:update_data, key],
          state_error: [:hash_data, key],
          # the args of crypto_init/3 and crypto_one_time/4 have no IV, so the options and the data
          # come one place earlier than in crypto_init/4 and crypto_one_time/5
          error: [:crypto_init, [:aes_128_ecb, "short", true]],
          error: [:crypto_init, [:aes_128_ecb, :not_iodata, true]],
          error: [:crypto_init, [:aes_128_ecb, key, :bad]],
          error: [:crypto_init, [:aes_128_ecb, key, [encrypt: :bad]]],
          error: [:crypto_init, [:aes_128_ecb, key, [padding: :bad]]],
          error: [:crypto_init, [:aes_128_ctr, key, true]],
          error: [:crypto_init, [:bad, key, true]],
          error: [:crypto_init, [:aes_128_ctr, "short", iv, true]],
          error: [:crypto_init, [:aes_128_ctr, key, "short", true]],
          error: [:crypto_init, [:aes_128_ctr, key, iv, :bad]],
          error: [:crypto_init, [:bad, key, iv, true]],
          error: [:crypto_one_time, [:aes_128_ecb, "short", data, true]],
          error: [:crypto_one_time, [:aes_128_ecb, key, :not_iodata, true]],
          error: [:crypto_one_time, [:aes_128_ecb, key, data, :bad]],
          error: [:crypto_one_time, [:aes_128_ctr, key, "short", data, true]],
          error: [:crypto_one_time, [:aes_128_ctr, key, iv, :not_iodata, true]],
          error: [:crypto_one_time, [:aes_128_ctr, key, iv, data, :bad]],
          error: [:crypto_update, [:not_state, data]],
          error: [:crypto_final, [:not_state]],
          error: [:crypto_get_data, [:not_state]],
          error: [:hash, [:bad, data]],
          error: [:hash, [:sha256, :not_iodata]],
          error: [:hash_init, [:bad]],
          error: [:hash_update, [:not_state, data]],
          error: [:hash_final, [:not_state]],
          error: [:cipher_info, [:bad]]
        ]

    {:crypto, crypto_binary, _path} = :code.get_object_code(:crypto)

    # What the compiler can't compile: on_load/0 and the Erlang stubs of the NIFs. The calls run the
    # hand ports of the NIFs.
    ported =
      for %{name: name, arity: arity, body: body} <- BeamFile.read(crypto_binary).functions,
          :nif_start in body or :on_load in body do
        {:crypto, name, arity}
      end

    BytecodeRunner.assert_runs_like_beam(source, calls, tmp_dir,
      other_modules: [crypto_binary],
      ported: ported
    )
  end

  # The sizes are given, since the BEAM aborts when it can't allocate an array, and the run would draw
  # them from any positive integers.
  test ":atomics", %{tmp_dir: tmp_dir} do
    assert_runs_like_beam_in_both_modes(:atomics, tmp_dir,
      args: atomics_args(),
      calls: 0
    )
  end

  # Runs the calls that take a reference of an array, which the :atomics test can't make.
  test ":atomics with arrays", %{tmp_dir: tmp_dir} do
    source = """
    -module(atomics_with_arrays).
    -export([run/2, error/2]).

    run(Opts, Calls) ->
        Ref = atomics:new(3, Opts),
        {[apply(atomics, Function, [Ref | Args]) || {Function, Args} <- Calls],
         [atomics:get(Ref, Index) || Index <- [1, 2, 3]]}.

    error(Function, Args) -> apply(atomics, Function, [atomics:new(3, []) | Args]).
    """

    calls = [
      run: [
        [],
        [
          info: [],
          put: [1, 5],
          add: [1, 2],
          add_get: [1, -10],
          sub: [2, 4],
          sub_get: [2, -1],
          exchange: [3, 7],
          compare_exchange: [3, 7, 8],
          compare_exchange: [3, 7, 9]
        ]
      ],
      # wraps around at both ends
      run: [
        [signed: true],
        [put: [1, 2 ** 63 - 1], add_get: [1, 1], sub_get: [1, 1], sub: [2, -(2 ** 63) + 1]]
      ],
      run: [
        [signed: false],
        [info: [], sub_get: [1, 1], add_get: [1, 1], sub: [2, 1], exchange: [3, 2 ** 64 - 1]]
      ],
      error: [:add, [0, 1]],
      error: [:add_get, [1, 2 ** 64]],
      error: [:compare_exchange, [1, 0, 2 ** 63]],
      error: [:exchange, [1, :abc]],
      error: [:get, [4]],
      error: [:put, [1, -(2 ** 63) - 1]],
      error: [:sub, [4, 1]],
      error: [:sub, [1, :abc]],
      error: [:sub_get, [1, 2 ** 64]]
    ]

    {:atomics, atomics_binary, _path} = :code.get_object_code(:atomics)

    ported = [
      {:atomics, :add, 3},
      {:atomics, :add_get, 3},
      {:atomics, :compare_exchange, 4},
      {:atomics, :exchange, 3},
      {:atomics, :get, 2},
      {:atomics, :info, 1},
      {:atomics, :put, 3}
    ]

    BytecodeRunner.assert_runs_like_beam(source, calls, tmp_dir,
      other_modules: [atomics_binary],
      ported: ported
    )
  end

  # The sizes are given, since the BEAM aborts when it can't allocate an array, and the run would draw
  # them from any positive integers.
  test ":counters", %{tmp_dir: tmp_dir} do
    assert_runs_like_beam_in_both_modes(:counters, tmp_dir,
      args: counters_args(),
      calls: 0,
      other_modules: [:atomics]
    )
  end

  # Runs the calls that take an array, which the :counters test can't make. info_size/1 leaves out the
  # memory, as that of a write_concurrency array depends on the number of schedulers. wrong_ref/3 gives
  # the reference of an array the tag of the other kind.
  test ":counters with arrays", %{tmp_dir: tmp_dir} do
    source = """
    -module(counters_with_arrays).
    -export([run/2, info_size/1, error/3, wrong_ref/3]).

    run(Opts, Calls) ->
        Ref = counters:new(3, Opts),
        {[apply(counters, Function, [Ref | Args]) || {Function, Args} <- Calls],
         [counters:get(Ref, Index) || Index <- [1, 2, 3]]}.

    info_size(Opts) -> maps:get(size, counters:info(counters:new(3, Opts))).

    error(Opts, Function, Args) -> apply(counters, Function, [counters:new(3, Opts) | Args]).

    wrong_ref(Opts, Function, Args) ->
        Array =
            case counters:new(3, Opts) of
                {atomics, Ref} -> {write_concurrency, Ref};
                {write_concurrency, Ref} -> {atomics, Ref}
            end,
        apply(counters, Function, [Array | Args]).
    """

    calls =
      for opts <- [[:atomics], [:write_concurrency]],
          call <- [
            run: [opts, [put: [1, 5], add: [1, 2], get: [1], add: [2, -10], sub: [3, 4]]],
            # wraps around at both ends
            run: [
              opts,
              [put: [1, 2 ** 63 - 1], add: [1, 1], get: [1], sub: [1, 1], add: [2, 2 ** 64 - 1]]
            ],
            info_size: [opts],
            error: [opts, :add, [0, 1]],
            error: [opts, :add, [1, 2 ** 64]],
            error: [opts, :add, [1, :abc]],
            error: [opts, :get, [4]],
            error: [opts, :get, [:abc]],
            error: [opts, :put, [4, 1]],
            error: [opts, :put, [1, 2 ** 63]],
            error: [opts, :put, [1, :abc]],
            error: [opts, :sub, [4, 1]],
            error: [opts, :sub, [1, 2 ** 64]],
            error: [opts, :sub, [1, :abc]],
            wrong_ref: [opts, :add, [1, 1]],
            wrong_ref: [opts, :get, [1]],
            wrong_ref: [opts, :info, []],
            wrong_ref: [opts, :put, [1, 1]],
            wrong_ref: [opts, :sub, [1, 1]]
          ] do
        call
      end

    {:atomics, atomics_binary, _atomics_path} = :code.get_object_code(:atomics)
    {:counters, counters_binary, _counters_path} = :code.get_object_code(:counters)

    ported = [
      {:atomics, :add, 3},
      {:atomics, :add_get, 3},
      {:atomics, :compare_exchange, 4},
      {:atomics, :exchange, 3},
      {:atomics, :get, 2},
      {:atomics, :info, 1},
      {:atomics, :put, 3}
    ]

    BytecodeRunner.assert_runs_like_beam(source, calls, tmp_dir,
      other_modules: [atomics_binary, counters_binary],
      ported: ported
    )
  end

  test ":unicode_util", %{tmp_dir: tmp_dir} do
    assert_runs_like_beam_in_both_modes(:unicode_util, tmp_dir,
      groups?: true,
      other_modules: [:lists],
      ported: [{:unicode_util, :gc, 1}]
    )
  end

  test ":unicode", %{tmp_dir: tmp_dir} do
    assert_runs_like_beam_in_both_modes(:unicode, tmp_dir,
      other_modules: [:lists, :unicode_util],
      ported: [{:unicode_util, :gc, 1}]
    )
  end

  test ":string", %{tmp_dir: tmp_dir} do
    assert_runs_like_beam_in_both_modes(:string, tmp_dir,
      other_modules: [:erlang, :lists, :unicode, :unicode_util],
      ported: [{:unicode_util, :gc, 1}]
    )
  end

  @tag :skip_on_windows
  test ":os", %{tmp_dir: tmp_dir} do
    assert_os_runs_like_beam(tmp_dir)
  end

  @tag :skip_on_unix
  test ":os on Windows", %{tmp_dir: tmp_dir} do
    # The client answers like a Unix BEAM, which takes any character in a variable's name. A Windows
    # BEAM raises on one above 0xFFFF.
    platform_known = %{{:getenv, 2} => "by design"}

    # Each call looks up every folder of PATH, or of the path it's given, with four extensions
    # through the VM's one file server, which other tests wait on too. No result is compared, since
    # both functions are skipped.
    left_out = [find_executable: 1, find_executable: 2]

    run = assert_os_runs_like_beam(tmp_dir, platform_known, left_out)

    assert Enum.all?(run.known, fn
             {{:getenv, [name, default]}, beam_result, js_result} ->
               Enum.any?(name, &(&1 > 0xFFFF)) and beam_result == {:error, :error, :badarg} and
                 js_result == {:ok, default}

             _other_known ->
               true
           end)
  end

  # filename picks its path rules by os:type/0, which is win32 on a Windows BEAM and {:unix, :web} on
  # the client.
  @tag :skip_on_windows
  test ":filename", %{tmp_dir: tmp_dir} do
    assert_runs_like_beam_in_both_modes(:filename, tmp_dir,
      args: filename_args(),
      known: %{
        # starts at the working directory, which is "/$hologram/files" on the client
        {:absname, 1} => "by design",
        # reads the home folder, the environment and the OS of the machine the BEAM runs on
        {:basedir, 2} => "by design",
        # reads the home folder, the environment and the OS of the machine the BEAM runs on
        {:basedir, 3} => "by design"
      },
      other_modules: [:lists, :os, :string, :unicode, :unicode_util]
    )
  end

  # filename picks its path rules by os:type/0, which is win32 on a Windows BEAM and {:unix, :web} on
  # the client.
  @tag :skip_on_windows
  test ":filelib", %{tmp_dir: tmp_dir} do
    # The run calls each function on the BEAM too, and these create the directories they're given.
    # test/elixir/hologram/compiler/bytecode/differential/file_changes_test.exs has them.
    creating = [ensure_dir: 1, ensure_path: 1]

    not_run = [module_info: 0, module_info: 1] ++ creating ++ filelib_waiting_functions()

    assert_runs_like_beam_in_both_modes(:filelib, tmp_dir,
      only: :filelib.module_info(:exports) -- not_run,
      args: filelib_args(),
      other_modules: [:filename, :lists, :os, :sets, :unicode, :unicode_util]
    )
  end

  # These wait for the file system, which raises in code that can't wait, so they run only as pausable
  # code. test/elixir/hologram/compiler/bytecode/differential/file_calls_test.exs has the results whose
  # order is up to the system.
  @tag :skip_on_windows
  test ":filelib functions that read files", %{tmp_dir: tmp_dir} do
    dir = FilesFixture.create!(tmp_dir)
    otp_opts = BytecodeRunner.otp_module_opts([:file, :re])

    run =
      assert_module_runs_like_beam(:filelib, tmp_dir,
        pausable: :listed,
        only: filelib_waiting_functions(),
        args: filelib_waiting_args(dir),
        # lists the working directory, which is "/$hologram/files" on the client
        known: %{{:wildcard, 1} => "by design"},
        other_modules: [
          :file,
          :filename,
          :gb_sets,
          :lists,
          :ordsets,
          :os,
          :re,
          :unicode,
          :unicode_util
        ],
        ported: Keyword.fetch!(otp_opts, :ported),
        setup_js: BytecodeRunner.files_js(dir)
      )

    # A pattern that starts with the directory gives the same files on both sides.
    refute Enum.any?(run.known, fn {{:wildcard, [pattern]}, _beam, _js} ->
             List.starts_with?(pattern, String.to_charlist(dir))
           end)
  end

  # The run calls each function on the BEAM too, so the ones that write aren't here, and neither are the
  # ones that open a file, which the client can't do yet (#3184).
  # test/elixir/hologram/compiler/bytecode/differential/file_changes_test.exs has the ones that write,
  # make and delete, and test/elixir/hologram/compiler/bytecode/differential/file_calls_test.exs the
  # ones that give a file's info or change the working directory.
  @tag :skip_on_windows
  test ":file", %{tmp_dir: tmp_dir} do
    dir = FilesFixture.create!(tmp_dir)
    files = FilesFixture.file_paths(dir)
    directories = FilesFixture.directory_paths(dir)
    paths = files ++ directories ++ FilesFixture.wrong_paths(dir)
    args = Enum.map(paths, &[&1])

    waiting_args = %{
      {:altname, 1} => args,
      {:list_dir, 1} => args,
      {:list_dir_all, 1} => args,
      {:read_file, 1} => args,
      {:read_file, 2} =>
        for(path <- paths, opts <- [[], [:raw], [:other], :raw], do: [path, opts])
    }

    otp_opts = BytecodeRunner.otp_module_opts([:file])

    opts = [
      other_modules: [:erl_posix_msg, :filename, :lists, :unicode],
      ported: Keyword.fetch!(otp_opts, :ported),
      setup_js: BytecodeRunner.files_js(dir)
    ]

    # These wait for the file system, which raises in code that can't wait.
    assert_module_runs_like_beam(
      :file,
      tmp_dir,
      [only: Map.keys(waiting_args), args: waiting_args, pausable: :listed] ++ opts
    )

    run =
      assert_runs_like_beam_in_both_modes(
        :file,
        tmp_dir,
        [
          only: [get_cwd: 0, get_cwd: 1, native_name_encoding: 0, read_link: 1, read_link_all: 1],
          args: %{
            {:get_cwd, 1} => [[~c"c:"], [~c"/"], [:c], [1]],
            {:read_link, 1} => args,
            {:read_link_all, 1} => args
          },
          known: %{
            # the working directory starts as "/$hologram/files" on the client
            {:get_cwd, 0} => "by design",
            # doesn't look whether there is anything at the path
            {:read_link, 1} => "#3188",
            # doesn't look whether there is anything at the path
            {:read_link_all, 1} => "#3188"
          }
        ] ++ opts
      )

    assert Enum.all?(run.known, fn
             {{:get_cwd, []}, _beam, js} -> js == {:ok, {:ok, ~c"/$hologram/files"}}
             {_read_link, _beam, js} -> js == {:ok, {:error, :einval}}
           end)
  end

  test ":uri_string", %{tmp_dir: tmp_dir} do
    run =
      assert_runs_like_beam_in_both_modes(:uri_string, tmp_dir,
        args: uri_string_args(),
        # These report the first bad part of a map, and the BEAM and the client each number atom keys in
        # the order they first see them, so with several bad parts each can report another one.
        known: %{
          {:normalize, 1} => "by design",
          {:normalize, 2} => "by design",
          {:percent_decode, 1} => "by design"
        },
        other_modules: [
          :erlang,
          :inet,
          :inet_parse,
          :lists,
          :maps,
          :proplists,
          :string,
          :unicode,
          :unicode_util
        ]
      )

    # Only the errors of a map with several parts are known to differ.
    assert Enum.all?(run.known, fn {{_name, [uri | _opts]}, beam, js} ->
             is_map(uri) and map_size(uri) > 1 and error_result?(beam) and error_result?(js)
           end)
  end

  # Character data nested deeper than JS recursion goes, which the BEAM reads. The module builds the
  # data itself, since node can't parse a literal this deep, and walks the result with the same
  # function, since a result this deep can't come back from node. Node's timeout is below the test's, so
  # a hang doesn't leave node running.
  @tag timeout: 180_000
  test "deeply nested character data", %{tmp_dir: tmp_dir} do
    source = """
    -module(deep_char_data).
    -export([walk/3, string_length/1, titlecase/1]).

    walk(Function, Kind, Depth) -> units(Function, unicode_util:Function(input(Kind, Depth)), []).

    string_length(Depth) -> string:length(nest([16#D800], fun(T) -> [T, <<"b">>] end, Depth)).

    titlecase(String) -> string:titlecase(String).

    input(list, Depth) -> nest([97], fun(T) -> [T] end, Depth);
    input(around, Depth) -> [nest(97, fun(T) -> [1, T, 2] end, Depth), 98];
    input(binary_after, Depth) -> nest(<<"a">>, fun(T) -> [T, <<"b">>] end, Depth);
    input(improper, Depth) -> nest([97], fun(T) -> [T | <<"b">>] end, Depth);
    input(invalid, Depth) -> nest(<<255>>, fun(T) -> [T] end, Depth);
    input(atom, Depth) -> nest(abc, fun(T) -> [T] end, Depth).

    nest(Leaf, _Wrap, 0) -> Leaf;
    nest(Leaf, Wrap, Depth) -> nest(Wrap(Leaf), Wrap, Depth - 1).

    units(Function, [Unit | Rest], Acc) -> units(Function, unicode_util:Function(Rest), [Unit | Acc]);
    units(_Function, [], Acc) -> lists:reverse(Acc);
    units(_Function, Other, Acc) -> {Other, lists:reverse(Acc)}.
    """

    depth = 50_000

    calls =
      for(
        function <- [:cp, :gc],
        kind <- [:list, :around, :binary_after, :improper, :invalid, :atom],
        do: {:walk, [function, kind, depth]}
      ) ++
        [{:string_length, [depth]}, {:titlecase, [<<97, 255>>]}]

    other_modules =
      Enum.map([:lists, :unicode, :unicode_util, :string], fn module ->
        {^module, binary, _path} = :code.get_object_code(module)
        binary
      end)

    BytecodeRunner.assert_runs_like_beam(source, calls, tmp_dir,
      other_modules: other_modules,
      ported: [{:unicode_util, :gc, 1}],
      timeout: 120_000
    )
  end

  # As plain functions, these run out of the JS stack here, so only the pausable ones run. The module
  # builds the nested data itself, since node can't parse a literal this deep.
  #
  # filename picks its path rules by os:type/0, which is win32 on a Windows BEAM and {:unix, :web} on
  # the client.
  @tag :skip_on_windows
  test ":filename functions, on 50,000 characters", %{tmp_dir: tmp_dir} do
    source = """
    -module(deep_filename).
    -export([run/3]).

    run(Function, Kind, Count) -> filename:Function(input(Kind, Count)).

    input(flat, Count) -> lists:duplicate(Count, $a);
    input(flat_path, Count) -> "/dir/" ++ lists:duplicate(Count, $a) ++ "/file.erl";
    input(flat_segments, Count) -> lists:append(lists:duplicate(Count div 2, "/a"));
    input(parts, Count) -> lists:duplicate(Count, ["/", [$a, b]]);
    input(nested_first, Count) -> nest("dir", fun(Name) -> [Name, "/a"] end, Count);
    input(nested_last, Count) -> nest("file", fun(Name) -> [$a, $/, Name] end, Count).

    nest(Name, _Wrap, 0) -> Name;
    nest(Name, Wrap, Count) -> nest(Wrap(Name), Wrap, Count - 1).
    """

    calls =
      for function <- [:basename, :dirname, :flatten],
          kind <- [:flat, :flat_path, :flat_segments, :parts, :nested_first, :nested_last],
          do: {:run, [function, kind, 50_000]}

    assert_pausable_code_runs_like_beam(source, calls, [:filename, :lists, :os], tmp_dir)
  end

  # As plain functions, these run out of the JS stack here, so only the pausable ones run.
  test ":maps.to_list/1 on an iterator, on 50,000 entries", %{tmp_dir: tmp_dir} do
    source = """
    -module(deep_maps).
    -export([ordered/2, unordered/1]).

    ordered(Map, Order) -> maps:to_list(maps:iterator(Map, Order)).

    unordered(Map) -> lists:sort(maps:to_list(maps:iterator(Map))).
    """

    map = Map.new(1..50_000, &{&1, -&1})
    calls = [ordered: [map, :ordered], ordered: [map, :reversed], unordered: [map]]

    assert_pausable_code_runs_like_beam(source, calls, [:lists, :maps], tmp_dir)
  end

  # As plain functions, these run out of the JS stack here, so only the pausable ones run.
  test "String functions, on 50,000 characters or matches", %{tmp_dir: tmp_dir} do
    source = """
    -module(deep_string).
    -export([downcase/1, replace/4, replace_fun/3, upcase/1]).

    downcase(String) -> 'Elixir.String':downcase(String, ascii).

    replace(Subject, Pattern, Replacement, Options) ->
      'Elixir.String':replace(Subject, Pattern, Replacement, Options).

    replace_fun(Subject, Pattern, Options) ->
      Fun = fun(Match) -> <<"<", Match/binary, ">">> end,
      'Elixir.String':replace(Subject, Pattern, Fun, Options).

    upcase(String) -> 'Elixir.String':upcase(String, ascii).
    """

    count = 50_000
    letters = String.duplicate("aB", div(count, 2))
    subject = String.duplicate("ab", count)

    calls = [
      downcase: [letters],
      replace: [subject, "b", "xy", []],
      replace: [subject, "b", "xy", [global: true]],
      replace: [subject, "b", "xy", [global: false]],
      replace: [String.duplicate("a-B-", div(count, 2)), ["a", "B"], "xy", []],
      replace_fun: [subject, "b", []],
      upcase: [letters]
    ]

    modules = [:binary, :lists, IO, Keyword, String]
    assert_pausable_code_runs_like_beam(source, calls, modules, tmp_dir)
  end

  # String is compiled, and the functions of String.Unicode with the tables are hand ports, as in a
  # build. The characters from U+20000 up have no case. contexts/2 puts each character between a letter
  # and a sigma, then between a sigma and a letter. Takes several seconds, and much longer on a slow CI
  # machine. Node's timeout is below the test's, so a hang doesn't leave node running.
  @tag timeout: 180_000
  test "string case modes", %{tmp_dir: tmp_dir} do
    source = """
    -module(string_case_modes).
    -export([capitalize/2, characters/3, contexts/2, downcase/1, downcase/2, upcase/1, upcase/2]).

    capitalize(String, Mode) -> 'Elixir.String':capitalize(String, Mode).

    downcase(String) -> 'Elixir.String':downcase(String).

    downcase(String, Mode) -> 'Elixir.String':downcase(String, Mode).

    upcase(String) -> 'Elixir.String':upcase(String).

    upcase(String, Mode) -> 'Elixir.String':upcase(String, Mode).

    characters(Function, Last, Mode) ->
      Text = << <<C/utf8, " ">> || C <- lists:seq(0, Last), C < 16#D800 orelse C > 16#DFFF >>,
      'Elixir.String':Function(Text, Mode).

    contexts(Last, Mode) ->
      Text =
        << <<16#391/utf8, C/utf8, 16#3A3/utf8, " ", 16#391/utf8, 16#3A3/utf8, C/utf8, 16#391/utf8, " ">>
          || C <- lists:seq(0, Last), C < 16#D800 orelse C > 16#DFFF >>,
      'Elixir.String':downcase(Text, Mode).
    """

    last = 0x1FFFF
    modes = [:default, :ascii, :greek, :turkic]

    character_calls =
      for function <- [:downcase, :upcase], mode <- modes -- [:ascii] do
        {:characters, [function, last, mode]}
      end

    # The :ascii mode of Elixir recurses once for each byte, which overflows the JS stack in plain
    # functions, so these run only as pausable code.
    ascii_character_calls =
      for function <- [:downcase, :upcase], do: {:characters, [function, last, :ascii]}

    strings = [
      "",
      "HoLoGrAm",
      "ΑΣ",
      "ΌΣΟΣ ΣΑΣ Σ",
      "ΑΣ.Β",
      "Α.Σ",
      "AΣ",
      "IΣ",
      "ΣΣ",
      "iİıI",
      "I\u0307İ\u0307",
      <<"ΑΣ", 255, "ΣI">>,
      <<0xC3, "AΣ", 0xE1, 0xB8, "aΣ">>,
      <<5::3>>,
      :abc
    ]

    string_calls =
      for function <- [:capitalize, :downcase, :upcase],
          string <- strings,
          mode <- [:bad | modes] do
        {function, [string, mode]}
      end

    default_mode_calls =
      for function <- [:downcase, :upcase], string <- strings, do: {function, [string]}

    calls =
      [{:contexts, [last, :default]}, {:contexts, [last, :greek]}] ++
        character_calls ++ string_calls ++ default_mode_calls

    other_modules =
      Enum.map(
        [:lists, :string, :unicode, :unicode_util, Enum, IO, String, String.Unicode],
        fn module ->
          {^module, binary, _path} = :code.get_object_code(module)
          binary
        end
      )

    string_unicode_mfas =
      for {String.Unicode, _fun, _arity} = mfa <- CallGraph.manually_ported_elixir_mfas(), do: mfa

    port_url = BytecodeRunner.import_url("assets/js/elixir/string/unicode.mjs")

    setup_js = """
    const port = await import("#{port_url}");

    // The file exports helpers too, whose names have no arity.
    for (const name of Object.keys(port).filter((name) => name.includes("/"))) {
      Interpreter.defineManuallyPortedFunction("String.Unicode", name, "public", port[name]);
    }
    """

    opts = [
      other_modules: other_modules,
      ported: [{:unicode_util, :gc, 1} | string_unicode_mfas],
      setup_js: setup_js,
      timeout: 120_000
    ]

    BytecodeRunner.assert_runs_like_beam(source, calls, tmp_dir, opts)

    binary = BytecodeRunner.compile_erlang(source)
    pausable_opts = Keyword.put(opts, :pausable, :listed)

    assert BytecodeRunner.run_js(binary, ascii_character_calls, tmp_dir, pausable_opts) ==
             BytecodeRunner.run_beam(binary, ascii_character_calls)
  end

  # The functions of Elixir that replaced hand-written ports. An app env that a call sets is tested in
  # "application env".
  test "Application.get_env/3, Code.ensure_loaded/1, Module.concat/1 and URI.encode/2",
       %{tmp_dir: tmp_dir} do
    source = """
    -module(former_elixir_ports).
    -export([concat/1, encode/2, encode_long/1, ensure_loaded/1, get_env/3]).

    concat(Parts) -> 'Elixir.Module':concat(Parts).

    encode(String, Predicate) -> 'Elixir.URI':encode(String, predicate(Predicate)).

    encode_long(Size) ->
      'Elixir.URI':encode(binary:copy(<<"a ">>, Size div 2), predicate(unreserved)).

    ensure_loaded(Module) -> 'Elixir.Code':ensure_loaded(Module).

    get_env(App, Key, Default) -> 'Elixir.Application':get_env(App, Key, Default).

    predicate(all) -> fun(_) -> true end;
    predicate(arity_2) -> fun(_, _) -> true end;
    predicate(lowercase) -> fun(Char) -> Char >= $a andalso Char =< $z end;
    predicate(none) -> fun(_) -> false end;
    predicate(not_space) -> fun(Char) -> Char =/= $\\s end;
    predicate(truthy) -> fun($a) -> keep; ($b) -> false; (_) -> nil end;
    predicate(unreserved) -> fun 'Elixir.URI':'char_unreserved?'/1;
    predicate(uppercase) -> fun(Char) -> Char >= $A andalso Char =< $Z end;
    predicate(Term) -> Term.
    """

    strings = [
      "",
      "abcXYZ019-._~",
      "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789",
      "Hello123",
      ":/?#[]@!$&'()*+,;=",
      "hello%20world",
      "line1\nline2\ttab",
      "café au lait",
      "全息图",
      <<255, ?A>>,
      <<5::3>>,
      :abc
    ]

    predicates = [
      :all,
      :arity_2,
      :lowercase,
      :none,
      :not_a_fun,
      :not_space,
      :truthy,
      :unreserved,
      :uppercase
    ]

    encode_calls =
      for string <- strings, predicate <- predicates, do: {:encode, [string, predicate]}

    calls =
      encode_calls ++
        [
          # Elixir. takes 7 of the 255 characters a name can have.
          concat: [[String.duplicate("A", 248)]],
          concat: [[String.duplicate("A", 249)]],
          encode_long: [20_000],
          ensure_loaded: [String.Chars],
          ensure_loaded: [URI],
          ensure_loaded: [MyModule],
          ensure_loaded: [1],
          get_env: [:my_app_not_set, :my_key, :default],
          get_env: ["my_app", :my_key, :default],
          get_env: [:elixir, :time_zone_database, nil]
        ]

    other_modules =
      Enum.map(
        [:binary, :elixir_aliases, Application, Code, Module, String.Chars, URI],
        fn module ->
          {^module, binary, _path} = :code.get_object_code(module)
          binary
        end
      )

    BytecodeRunner.assert_runs_like_beam(source, calls, tmp_dir, other_modules: other_modules)
  end

  # The env is global on the BEAM and the file is async, so the calls use apps no other test does, and
  # clean up after themselves. What get_all_env/1 gives is sorted, since its order is unspecified on the
  # BEAM. A timeout of 0 and invalid ones aren't tested, since the BEAM exits with them and the client
  # ignores them. A non-atom key isn't given to Application, since it prints a deprecation warning then.
  test "application env", %{tmp_dir: tmp_dir} do
    source = """
    -module(application_env_calls).
    -export([
      application/2, application_config/1, delete_env/3, erlang/4, erlang_config/1, get_all_env/1,
      no_application/0, put_all_env/1, put_all_env/2, put_env/4, set_config/2, set_env/1, set_env/2
    ]).

    application(Value, Opts) ->
      try
        [
          'Elixir.Application':get_all_env(env_calls),
          'Elixir.Application':delete_env(env_calls, a),
          'Elixir.Application':put_env(env_calls, a, old),
          'Elixir.Application':put_env(env_calls, a, Value),
          'Elixir.Application':put_env(env_calls, b, Value, Opts),
          'Elixir.Application':get_env(env_calls, a, default),
          'Elixir.Application':get_env(env_calls, c, default),
          'Elixir.Application':fetch_env(env_calls, b),
          'Elixir.Application':fetch_env(env_calls, c),
          lists:sort('Elixir.Application':get_all_env(env_calls)),
          'Elixir.Application':get_all_env(env_calls_empty),
          'Elixir.Application':delete_env(env_calls, a),
          'Elixir.Application':get_all_env(env_calls),
          'Elixir.Application':delete_env(env_calls, b, Opts),
          'Elixir.Application':fetch_env(env_calls, b),
          'Elixir.Application':get_all_env(env_calls)
        ]
      after
        clean_up(env_calls)
      end.

    application_config(no_opts) ->
      with_config(fun() -> 'Elixir.Application':put_all_env(config()) end);
    application_config(Opts) ->
      with_config(fun() -> 'Elixir.Application':put_all_env(config(), Opts) end).

    clean_up(App) ->
      [application:unset_env(App, Key, [{persistent, true}])
        || {Key, _Value} <- application:get_all_env(App)].

    config() ->
      [{env_calls, [{a, 1}, {b, [{c, 2}]}]}, {env_calls_other, [{a, 3}]}, {env_calls_empty, []}].

    delete_env(App, Key, Opts) -> 'Elixir.Application':delete_env(App, Key, Opts).

    erlang(App, Key, Value, Opts) ->
      try
        [
          application:unset_env(App, Key),
          application:set_env(App, Key, old),
          application:set_env(App, Key, Value),
          application:get_env(App, Key),
          application:get_all_env(App),
          application:unset_env(App, Key),
          application:get_env(App, Key),
          application:set_env(App, Key, Value, Opts),
          application:get_env(App, Key, default),
          application:unset_env(App, Key, Opts),
          application:get_env(App, Key, default),
          application:get_all_env(App)
        ]
      after
        clean_up(App)
      end.

    erlang_config(no_opts) -> with_config(fun() -> application:set_env(config()) end);
    erlang_config(Opts) -> with_config(fun() -> application:set_env(config(), Opts) end).

    get_all_env(App) -> 'Elixir.Application':get_all_env(App).

    no_application() ->
      [
        application:get_env(a),
        application:get_all_env(),
        application:get_application(),
        application:get_key(vsn),
        application:get_all_key()
      ].

    put_all_env(Config) -> 'Elixir.Application':put_all_env(Config).

    put_all_env(Config, Opts) -> 'Elixir.Application':put_all_env(Config, Opts).

    put_env(App, Key, Value, Opts) -> 'Elixir.Application':put_env(App, Key, Value, Opts).

    set_config(Config, Opts) -> application_controller:set_env(Config, Opts).

    set_env(Config) -> application:set_env(Config).

    set_env(Config, Opts) -> application:set_env(Config, Opts).

    with_config(SetConfig) ->
      Apps = [env_calls, env_calls_other, env_calls_empty],
      try
        application:set_env(env_calls, a, old),
        application:set_env(env_calls, kept, 0),
        [SetConfig() | [lists:sort(application:get_all_env(App)) || App <- Apps]]
      after
        [clean_up(App) || App <- Apps]
      end.
    """

    opts_values = [
      [],
      [persistent: true],
      [timeout: 1000],
      [timeout: :infinity],
      [persistent: true, timeout: 1000]
    ]

    app = :env_calls

    # Configs the checks refuse. With the :abc one of set_config below, they cover every message of
    # theirs. The ones with several mistakes show the order of the checks.
    bad_configs = [
      [{app, a: 1}, {app, b: 2}],
      [{app, [:a]}, {app, b: 2}],
      [{app, [:a]}, {:env_calls_other, 1}],
      [{app, a: 1}, {:env_calls_other, 1}],
      [{app, a: 1} | :abc],
      [{1.5, a: 1}],
      [{{:a, 1}, a: 1}],
      [{1.5, 1}],
      [{app, 1}],
      [{app, 1} | :abc],
      [{:"a b", 1}],
      [{:"é ż", [{:"a b", 1}, {:"a b", 2}]}],
      [{app, [{:a, 1}, {:b, 2}, {:a, 3}]}],
      [{app, [{:a, 1}, {:a, 2} | :abc]}],
      [{app, [{:a, 1} | :abc]}],
      [{app, [{:a, 1}, {1.5, 1}]}],
      [{app, [{%{a: [1, -2]}, 1}]}],
      [{app, [:a]}],
      [{app, [:a | :abc]}],
      [{app, [{:a, 1, 2}]}],
      [{app, [[]]}],
      [:abc],
      [:"é ż"],
      [{:a, 1}],
      [{app, [], 1}],
      [kernel: [distributed: :abc]],
      [kernel: [distributed: [:abc]]],
      [kernel: [distributed: [{:a, 1}]]],
      [kernel: [distributed: [{"a", []}]]],
      [kernel: [distributed: [{:a, 1.5, []}]]],
      [kernel: [distributed: [{:a, :abc, []}]]],
      [kernel: [distributed: [{:a, 1, :b}]]],
      [kernel: [distributed: [{:a, 1, [], 2}]]],
      [kernel: [distributed: [{:a, []} | :abc]]],
      [kernel: [{:distributed, [{:a, []}, {:b, 1, [:c]}, {:d, :infinity, []}]}, :abc]]
    ]

    # Configs whose wrong term the client prints in another way than the BEAM, with the client's text.
    other_text_configs = [
      {[{"app", a: 1}], "application: <<97,112,112>>; application name must be an atom"},
      {[{~c"app", a: 1}], "application: [97,112,112]; application name must be an atom"},
      {[{"app", 1}], "application: <<97,112,112>>; parameters must be a list"},
      {[{app, [{"a", 1}]}], "application: env_calls; invalid parameter name: <<97>>"},
      {[{app, [~c"a"]}], "application: env_calls; invalid parameter: [97]"},
      {["app"], "invalid application config: <<97,112,112>>"},
      {[Enum.to_list(1..40)], "invalid application config: [#{Enum.join(1..40, ",")}]"}
    ]

    put_calls =
      for opts <- opts_values, value <- [1, nil, %{a: [~c"b", "c"]}] do
        {:application, [value, opts]}
      end

    erlang_calls =
      for {app, key} <- [{app, :a}, {"env_calls", "a"}, {{app, 1}, [1.5]}],
          opts <- opts_values ++ [1000, :infinity] do
        {:erlang, [app, key, "value", opts]}
      end

    config_calls =
      for name <- [:application_config, :erlang_config], opts <- [:no_opts | opts_values] do
        {name, [opts]}
      end

    bad_config_calls =
      Enum.flat_map(bad_configs, fn config ->
        [
          put_all_env: [config],
          put_all_env: [config, []],
          set_env: [config],
          set_env: [config, []]
        ]
      end)

    other_text_calls = for {config, _text} <- other_text_configs, do: {:set_config, [config, []]}

    beam_results =
      for {config, text} <- other_text_configs, into: %{} do
        {{:set_config, [config, []]}, {:ok, {:error, String.to_charlist(text)}}}
      end

    calls =
      put_calls ++
        erlang_calls ++
        config_calls ++
        bad_config_calls ++
        other_text_calls ++
        [
          no_application: [],
          delete_env: ["app", :a, []],
          delete_env: [app, :a, :abc],
          get_all_env: ["app"],
          put_all_env: [[]],
          put_all_env: [:abc],
          put_all_env: [[], :abc],
          put_env: ["app", :a, 1, []],
          put_env: [app, :a, 1, :abc],
          set_config: [:abc, []],
          set_config: [[{app, :abc}], []],
          set_env: [:abc],
          set_env: [[], :abc]
        ]

    otp_opts =
      BytecodeRunner.otp_module_opts([
        :application,
        :application_controller,
        :epp,
        :erl_features,
        :erl_scan,
        :erlang,
        :io_lib,
        :io_lib_format,
        :io_lib_pretty,
        :lists,
        :maps,
        :proplists,
        :string,
        :unicode,
        :unicode_util
      ])

    {Application, binary, _path} = :code.get_object_code(Application)

    opts =
      otp_opts
      |> Keyword.update!(:other_modules, &[binary | &1])
      |> Keyword.put(:beam_results, beam_results)

    BytecodeRunner.assert_runs_like_beam(source, calls, tmp_dir, opts)
  end

  test ":elixir_aliases", %{tmp_dir: tmp_dir} do
    run =
      assert_runs_like_beam_in_both_modes(:elixir_aliases, tmp_dir,
        args: elixir_aliases_args(),
        # The generated module c is one of OTP's, which the BEAM loads and the client doesn't have.
        known: %{{:ensure_loaded, 3} => "by design"},
        other_modules: [:erlang],
        skipped: [
          # every call that doesn't raise reaches elixir_config:is_bootstrap/0, which this test's
          # runtime doesn't load
          inspect: 1
        ]
      )

    # Only the calls with the module c are known to differ.
    assert Enum.all?(run.known, fn {{_name, [_meta, module, _env]}, beam, js} ->
             module == :c and beam == {:ok, :ok} and error_result?(js)
           end)
  end

  # Its other exports write to the running compiler's config server.
  test ":elixir_config", %{tmp_dir: tmp_dir} do
    assert_runs_like_beam_in_both_modes(:elixir_config, tmp_dir, only: [identifier_tokenizer: 0])
  end

  # The client writes the settings out by hand, so this fails when a version of Elixir adds one or
  # changes its default. Mix changes some of them in this VM, so they come from an Erlang node that
  # starts only Elixir.
  test "the client has the settings of :elixir_config", %{tmp_dir: tmp_dir} do
    elixir_ebin = Application.app_dir(:elixir, "ebin")

    {:ok, peer, _node} =
      :peer.start_link(%{
        args: [~c"-pa", String.to_charlist(elixir_ebin)],
        connection: :standard_io
      })

    {:ok, _apps} = :peer.call(peer, :application, :ensure_all_started, [:elixir])
    all_settings = :peer.call(peer, :ets, :tab2list, [:elixir_config])
    :peer.stop(peer)

    # Some versions of Elixir 1.19 have initial_dbg_callback, which only Mix's compiler reads.
    settings = List.keydelete(all_settings, :initial_dbg_callback, 0)

    assert {{:uri, "https"}, 443} in settings

    calls = for {key, _value} <- settings, do: {:get, [key]}
    {:elixir_config, binary, _path} = :code.get_object_code(:elixir_config)
    results = BytecodeRunner.run_js(binary, calls, tmp_dir)

    client_settings =
      Enum.zip_with(settings, results, fn {key, _value}, result -> {key, result} end)

    assert client_settings == for({key, value} <- settings, do: {key, {:ok, value}})
  end

  # Elixir 1.20 dropped jaro_similarity/2.
  if Version.match?(System.version(), "< 1.20.0") do
    test ":elixir_utils", %{tmp_dir: tmp_dir} do
      assert_runs_like_beam_in_both_modes(:elixir_utils, tmp_dir,
        only: [jaro_similarity: 2],
        args: %{
          {:jaro_similarity, 2} => [
            ["", ""],
            ["", "abc"],
            ["martha", "martha"],
            ["martha", "marhta"],
            ["dwayne", "duane"],
            ["e\u0301clair", "eclair"]
          ]
        },
        other_modules: [:lists, :unicode_util]
      )
    end
  end

  test "Integer", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(Integer, tmp_dir,
      other_modules: [:erlang],
      skipped: [
        # every call that returns a value reaches Kernel.**/2, which this test's runtime doesn't load
        pow: 2
      ]
    )
  end

  test "Keyword", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(Keyword, tmp_dir,
      other_modules: [:lists, :maps, Enum, Enumerable, Enumerable.List]
    )
  end

  # The BEAM's number of schedulers depends on the machine, while the client has one.
  test "System.schedulers/0 and System.schedulers_online/0", %{tmp_dir: tmp_dir} do
    source = """
    -module(scheduler_counts).
    -export([valid/1]).

    valid(Function) ->
      Count = apply('Elixir.System', Function, []),
      is_integer(Count) andalso Count >= 1.
    """

    calls = [valid: [:schedulers], valid: [:schedulers_online]]
    {System, system_binary, _path} = :code.get_object_code(System)

    BytecodeRunner.assert_runs_like_beam(source, calls, tmp_dir, other_modules: [system_binary])
  end

  test "Tuple", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(Tuple, tmp_dir, other_modules: [:erlang])
  end

  describe "module_info/0,1" do
    # The exports come in another order on the server, which gives them as the modules got loaded.
    defp sort_exports({:ok, [{:module, _module} | _items] = info}),
      do: {:ok, Keyword.update!(info, :exports, &Enum.sort/1)}

    defp sort_exports(result), do: result

    # What the client gives for each item of module_info/0, after comparing the ones it gives whole,
    # and the results of module_info/1, with the server.
    defp client_module_info(module, tmp_dir) do
      {^module, binary, _path} = :code.get_object_code(module)
      items = [:functions, :md5, :module, :native, :native_addresses, :nifs]
      unknown_items = [:unknown, "md5", nil]

      calls =
        Enum.map(
          items ++ unknown_items ++ [:attributes, :compile, :exports],
          &{:module_info, [&1]}
        )

      js_results =
        BytecodeRunner.run_js_with_stacktrace(
          binary,
          [{:module_info, []} | calls],
          tmp_dir,
          functions: MapSet.new(module_info: 0, module_info: 1),
          module_info?: true
        )

      [{:ok, server_info} | server_results] =
        binary
        |> BytecodeRunner.run_beam_with_stacktrace([{:module_info, []} | calls])
        |> Enum.map(&sort_exports/1)

      [{:ok, client_info} | client_results] = Enum.map(js_results, &sort_exports/1)

      same_count = length(items ++ unknown_items)

      [calls, server_results, client_results]
      |> Enum.zip()
      |> Enum.take(same_count)
      |> Enum.each(fn {call, server_result, client_result} ->
        assert {call, compare(server_result, client_result, strict: true)} == {call, :same}
      end)

      assert Keyword.keys(client_info) == Keyword.keys(server_info)

      for item <- [:module, :exports, :md5] do
        assert client_info[item] == server_info[item]
      end

      assert [{:ok, attributes}, {:ok, compile}, {:ok, exports}] =
               Enum.drop(client_results, same_count)

      assert attributes == client_info[:attributes]
      assert compile == client_info[:compile]
      assert Enum.sort(exports) == client_info[:exports]

      client_info
    end

    test "Erlang module", %{tmp_dir: tmp_dir} do
      info = client_module_info(:lists, tmp_dir)

      assert info[:attributes] == :lists.module_info(:attributes)
      assert info[:compile] == [version: :lists.module_info(:compile)[:version]]
    end

    test "Elixir module", %{tmp_dir: tmp_dir} do
      info = client_module_info(Enum, tmp_dir)

      assert info[:attributes] == Enum.module_info(:attributes)
      assert info[:compile] == [version: Enum.module_info(:compile)[:version]]
    end

    test "module with an attribute that isn't public", %{tmp_dir: tmp_dir} do
      server_attributes = Link.module_info(:attributes)
      assert Keyword.has_key?(server_attributes, :external_resource)

      info = client_module_info(Link, tmp_dir)

      assert info[:attributes] == Keyword.take(server_attributes, [:vsn, :behaviour])
      assert Keyword.keys(info[:compile]) == [:version]
    end

    # The server can answer for it differently from its BEAM file.
    test "preloaded module with NIFs", %{tmp_dir: tmp_dir} do
      info = client_module_info(:erl_tracer, tmp_dir)
      server_compile = :erl_tracer.module_info(:compile)

      assert info[:attributes] == :erl_tracer.module_info(:attributes)
      assert info[:compile] == Keyword.take(server_compile, [:version])
    end
  end

  # Runs the module as plain code, then with the functions that can pause compiled as pausable (see
  # :listed in BytecodeRunner.run_js/4). With groups?: true, runs those a second time without
  # stacktraces, which puts the ones that call each other in a cycle into one JS function (see
  # Hologram.Compiler.Bytecode.CallGroups). Returns the plain run.
  defp assert_runs_like_beam_in_both_modes(module, tmp_dir, opts) do
    [run | _pausable_runs] = all_runs_like_beam(module, tmp_dir, opts)

    run
  end

  # Does what assert_runs_like_beam_in_both_modes/3 does, and returns the runs of all the modes.
  defp all_runs_like_beam(module, tmp_dir, opts) do
    {groups?, opts} = Keyword.pop(opts, :groups?, false)
    group_modes = if groups?, do: [[pausable: :listed, stacktraces?: false]], else: []
    modes = [[], [pausable: :listed] | group_modes]

    assert_module_runs_like_beam_in_modes(module, tmp_dir, modes, opts)
  end

  defp assert_os_runs_like_beam(tmp_dir, platform_known \\ %{}, left_out \\ []) do
    # The run calls each function on the BEAM too. There cmd/1 and cmd/2 would run drawn strings in a
    # shell, and internal_init_cmd_shell/0 sets the shell they use for the whole VM.
    with_side_effects = [cmd: 1, cmd: 2, internal_init_cmd_shell: 0]

    only =
      :os.module_info(:exports) --
        ([module_info: 0, module_info: 1] ++ with_side_effects ++ left_out)

    assert_runs_like_beam_in_both_modes(:os, tmp_dir,
      only: only,
      known:
        Map.merge(
          %{
            # reads the environment of the BEAM's OS process
            {:getenv, 0} => "by design",
            # reads the BEAM's clock, which starts from another origin
            {:perf_counter, 1} => "by design",
            # reads the OS the BEAM runs on
            {:type, 0} => "by design",
            # reads the version of the OS the BEAM runs on
            {:version, 0} => "by design"
          },
          platform_known
        ),
      other_modules: [:erlang],
      skipped: [
        # every call reaches filename:pathtype/1, which this test's runtime doesn't load
        find_executable: 1,
        # every call reaches filename:pathtype/1, which this test's runtime doesn't load
        find_executable: 2
      ]
    )
  end

  # Generated args are never a list of atoms and binaries, so no generated call returns a value.
  defp elixir_aliases_args do
    parts = [[Foo, "Bar"], [nil, Foo], ["Elixir.Foo", :bar], [], [String, "Tokenizer"]]

    # Elixir. takes 7 of the 255 characters a name can have.
    longest_name_parts = [String.duplicate("A", 248)]
    too_long_name_parts = [String.duplicate("A", 249)]

    # The modules that the part lists give. The client makes the args of all calls first, so it has
    # these atoms whichever call runs first, and no atom has the name they make together.
    modules = [Elixir, Foo, Foo.Bar, :"Elixir.Foo.bar", String.Tokenizer]

    common_args = Enum.map([too_long_name_parts | parts], &[&1])

    %{
      {:concat, 1} => [[longest_name_parts] | common_args],
      {:safe_concat, 1} => [[modules] | common_args]
    }
  end

  defp invalid_utf8, do: [<<255>>, <<0xC0, 0x80>>, <<0xED, 0xA0, 0x80>>, <<"a", 0xC3>>]

  # Drawn patterns rarely match the drawn subject, and drawn options are rarely valid for it.
  defp binary_args do
    # What each fun returns or raises. The first five make valid replacements.
    replacement_funs =
      Enum.map(
        [
          {:args},
          {{:value, ["<", [?a, "b"], [] | ">"]}},
          {{:value, []}},
          {{:value, "X"}, {:value, ["Y", ?z]}},
          {{:value, 5}},
          {{:value, :foo}},
          {{:value, <<5::3>>}},
          {{:value, ["b" | :foo]}},
          {{:value, ["b", 300]}},
          {{:value, "X"}, {:raise, :error}},
          {{:raise, :error}},
          {{:raise, :throw}},
          {{:raise, :exit}}
        ],
        &MadeFun.build(1, &1)
      )

    replacements = ["[]", "", :abc, 5, ["[]"], <<5::3>>, MadeFun.build(2, {:args})]

    subjects_and_patterns = [
      {"abcabc", "b"},
      {"abcabc", ["bc", "a"]},
      {"abcabc", "abcabc"},
      {"abc", "x"},
      {"", "b"},
      {<<255, 0, 255>>, <<255>>},
      {"abc", ""},
      {"abc", []},
      {"abc", ["b", :abc]},
      {"abc", :abc},
      {:abc, "b"},
      {<<5::3>>, "b"}
    ]

    valid_options = [
      [],
      [:global],
      [scope: {2, 4}],
      [:global, scope: {6, -4}],
      [:global, scope: {0, 0}]
    ]

    insert_options = [
      [insert_replaced: 1],
      [:global, insert_replaced: [2, 0, 1, 1]],
      [insert_replaced: []],
      [insert_replaced: 5],
      [insert_replaced: [5]],
      [insert_replaced: [1, 5]],
      [insert_replaced: 1, insert_replaced: 5],
      [insert_replaced: 5, insert_replaced: 1],
      [scope: {0, 2}, insert_replaced: 5],
      [scope: {0, 0}, insert_replaced: 5],
      [insert_replaced: 10 ** 30],
      [insert_replaced: -1],
      [insert_replaced: :a]
    ]

    bad_options = [[:bad], [:global | :bad], :bad, [scope: {0, 10}], [scope: {0, -1}]]

    replace_3 =
      for {subject, pattern} <- subjects_and_patterns,
          replacement <- replacements ++ replacement_funs,
          do: [subject, pattern, replacement]

    # Each kind of replacement with every option, and each made-up fun with the valid ones.
    replace_4 =
      for(
        {subject, pattern} <- subjects_and_patterns,
        replacement <- ["[]", :abc, hd(replacement_funs)],
        options <- valid_options ++ insert_options ++ bad_options,
        do: [subject, pattern, replacement, options]
      ) ++
        for(
          replacement <- replacement_funs,
          options <- valid_options,
          do: ["abcabc", "b", replacement, options]
        )

    ranges = [
      {0, 0},
      {0, 3},
      {1, 2},
      {3, -2},
      {3, 0},
      {0, 4},
      {4, 0},
      {-1, 1},
      {0, -1},
      {0, :abc}
    ]

    bin_to_list_2 =
      for subject <- ["abc", <<0, 255, 128>>, :abc, <<5::3>>],
          range <- [:abc | ranges],
          do: [subject, range]

    bin_to_list_3 =
      for [subject, {position, length}] <- bin_to_list_2, do: [subject, position, length]

    %{
      {:bin_to_list, 1} => Enum.map(["", "abc", <<0, 255, 128>>, "全息图", :abc, <<5::3>>], &[&1]),
      {:bin_to_list, 2} => bin_to_list_2,
      {:bin_to_list, 3} => bin_to_list_3,
      {:replace, 3} => replace_3,
      {:replace, 4} => replace_4
    }
  end

  # Drawn binaries and lists are almost never numbers in the drawn base, drawn time units are rarely
  # valid and drawn datetimes rarely exist.
  defp erlang_args do
    integers = [
      {"1111", 2},
      {"-" <> String.duplicate("1", 70), 2},
      {"177", 8},
      {"0", 10},
      {"+0", 10},
      {"-0", 10},
      {"+123", 10},
      {"-123", 10},
      {"00123", 10},
      {"123456789012345678901234567890", 10},
      {"-123456789012345678901234567890", 10},
      {"aBcD", 16},
      {"ffffffffffffffffff", 16},
      {"-ffffffffffffffffff", 16},
      {"YZ", 36},
      {"zzzzzzzzzzzzzzzz", 36},
      {"", 10},
      {"+", 10},
      {"-", 10},
      {"+-123", 10},
      {"12-3", 10},
      {"123", 2},
      {"123", 1},
      {"123", 37},
      {"123", :abc},
      {<<255>>, 36},
      {:abc, 10}
    ]

    lists =
      for {binary, base} <- integers,
          do: {if(is_binary(binary), do: :binary.bin_to_list(binary), else: binary), base}

    long_binaries = [
      String.duplicate("a", 255),
      String.duplicate("a", 256),
      String.duplicate("a", 255) <> <<0xFF>>,
      :binary.copy(<<0xFF>>, 1_021)
    ]

    atom_binaries =
      ["", "Elixir.Kernel", "全息图", <<0xEF, 0xBB, 0xBF, "a">>, <<1::3>>, :abc] ++
        long_binaries ++ invalid_utf8()

    %{
      # Only the allocators that are the same on every BEAM and on the client. alloc_info/1 has more
      # options for sys_alloc on Linux.
      {:alloc_info, 1} => [[:test_alloc], [[:test_alloc]], [:foo], [[]]],
      {:alloc_sizes, 1} => [[[:sys_alloc, :test_alloc]], [:sys_alloc], [:foo], [[]]],
      {:atom_to_binary, 1} => Enum.map([:"", Kernel, :全息图, 1], &[&1]),
      {:binary_to_atom, 1} => Enum.map(atom_binaries, &[&1]),
      {:binary_to_integer, 1} =>
        for({binary, _base} <- [{<<5::3>>, 10} | integers], do: [binary]),
      {:binary_to_integer, 2} =>
        for({binary, base} <- [{<<5::3>>, 10} | integers], do: [binary, base]),
      {:convert_time_unit, 3} => convert_time_unit_args(),
      {:format_cpu_topology, 1} => [
        [:undefined],
        [[]],
        [[{:cpu, -1, 0, -1, 0, 0, 0}]],
        [[{:cpu, -1, 0, -1, 0, 0, 0}, {:cpu, -1, 0, -1, 1, 0, 1}]],
        [[{:cpu, -1, 0, -1, 0, 0, 0}, {:cpu, -1, 0, -1, 0, 1, 1}, {:cpu, -1, 1, -1, 0, 0, 2}]],
        [[{:cpu, 0, 0, -1, 0, 0, 0}, {:cpu, 1, 1, -1, 0, 0, 1}]],
        [[{:cpu, -1, 0, 0, 0, 0, 0}, {:cpu, -1, 0, 1, 0, 0, 1}]],
        [[{:cpu, 0, 0, -1, 0, 0, 0}, {:cpu, -1, 1, 1, 0, 0, 1}]],
        [:abc],
        [[:abc]]
      ],
      {:fun_info, 1} => [
        [&:erlang.node/0],
        [&:erlang.abs/1],
        [&Enum.map/2],
        [MadeFun.build(0, {:args})],
        [MadeFun.build(1, {:args})],
        [MadeFun.build(2, {:args, {:value, 1}})],
        [:abc]
      ],
      {:garbage_collect, 1} => [[:abc], [1]],
      {:garbage_collect, 2} => [
        [1, []],
        [1, [type: :minor]],
        [1, [type: :abc]],
        [1, [async: 1]],
        [1, [:abc]],
        [1, :abc]
      ],
      # 304 and 844_848 have the low byte of ?0, so these always differ, for the :known entries.
      {:list_to_integer, 1} =>
        for(list <- [[304], [?1 | ?2], [?1, :abc]] ++ Enum.map(lists, &elem(&1, 0)), do: [list]),
      {:list_to_integer, 2} =>
        for(
          {list, base} <- [{[844_848], 16}, {[?1 | ?2], 10}, {[?1, :abc], 10}] ++ lists,
          do: [list, base]
        ),
      {:localtime_to_universaltime, 1} => localtime_to_universaltime_args(),
      {:suspend_process, 1} => [[:abc], [1]],
      {:suspend_process, 2} => [
        [1, []],
        [1, [:asynchronous]],
        [1, [asynchronous: 1]],
        [1, [:unless_suspending]],
        [1, [:abc]],
        [1, :abc]
      ]
    }
  end

  defp convert_time_unit_args do
    units = [
      :second,
      :millisecond,
      :microsecond,
      :nanosecond,
      :native,
      :perf_counter,
      :seconds,
      :milli_seconds,
      :micro_seconds,
      :nano_seconds,
      1,
      7
    ]

    valid =
      for from <- units,
          to <- units,
          time <- [0, 1, 1_500, -1_500, 10 ** 30],
          do: [time, from, to]

    invalid = [
      [1.0, :second, :second],
      [1, :banana, :second],
      [1, :second, 0],
      [1, 0, :second],
      [1, -1, :second],
      [1, :second, 1.5],
      [1, "second", :second]
    ]

    valid ++ invalid
  end

  # No time zone changes its offset near noon on the valid dates.
  defp localtime_to_universaltime_args do
    Enum.map(
      [
        {{2026, 1, 15}, {12, 0, 0}},
        {{2026, 7, 15}, {12, 0, 0}},
        {{1901, 12, 31}, {23, 59, 59}},
        {{2_147_483_647, 1, 1}, {0, 0, 0}},
        {{2023, 13, 1}, {0, 0, 0}},
        {{2023, 2, 29}, {0, 0, 0}},
        {{2023, 1, 1}, {24, 0, 0}},
        {{2023, 1, 1}, {0, 60, 0}},
        {{2023, 1, 1}, {0, 0, 60}},
        {{2023, 1, 1}, {0, 0, 1.0}},
        {{2023, 1}, {0, 0, 0}},
        {{2023, 1, 1}, {0, 0}},
        {{2023, 1, 1}},
        :a
      ],
      &[&1]
    )
  end

  # Drawn paths rarely have a "." or ".." segment. None of these segments exists under its cwd, so the
  # BEAM finds no link either.
  defp filelib_args do
    paths = [
      "",
      ".",
      "..",
      "a",
      "a/b/",
      "a/..",
      "a/../..",
      "a/../b",
      "./a/./b",
      "a/b/c/../../..",
      "/a/b",
      <<255, 254>>
    ]

    charlists = [~c"", ~c"..", ~c"a/b", ~c"a/..", ~c"a/../..", ~c"a/../b", ~c"/a/b"]
    cwds = ["/nonexistent_cwd", ~c"/nonexistent_cwd", :nonexistent_cwd]

    %{
      {:safe_relative_path, 2} =>
        for(path <- paths ++ charlists ++ [:a, 123], cwd <- cwds, do: [path, cwd]) ++
          [["nonexistent_path", ""], [~c"nonexistent_path", ~c""], ["a", 123]]
    }
  end

  defp filelib_waiting_functions do
    [
      file_size: 1,
      find_file: 2,
      find_file: 3,
      find_source: 1,
      find_source: 2,
      find_source: 3,
      fold_files: 5,
      is_dir: 1,
      is_file: 1,
      is_regular: 1,
      last_modified: 1,
      wildcard: 1,
      wildcard: 2
    ]
  end

  # The paths lead to the files of FilesFixture in the given directory.
  defp filelib_waiting_args(dir) do
    files = FilesFixture.file_paths(dir)
    wrong_paths = FilesFixture.wrong_paths(dir)

    paths = files ++ FilesFixture.directory_paths(dir) ++ wrong_paths
    args = Enum.map(paths, &[&1])

    charlist_dir = String.to_charlist(dir)
    many = charlist_dir ++ ~c"/many"
    one = charlist_dir ++ ~c"/one"
    rules = [{~c"/one", ~c"/many"}, {~c"", ~c""}]
    source_rules = [{~c".beam", ~c".erl", rules}]

    patterns = [
      ~c"*",
      ~c"many/*",
      ~c"**/*.txt",
      ~c"{one,many}/a.*",
      ~c"m*/[ab].???",
      ~c"x*"
    ]

    # A directory has no time on the client, and its size there is made up.
    %{
      {:file_size, 1} => Enum.map(files ++ wrong_paths, &[&1]),
      {:find_file, 2} => [
        [~c"a.txt", one],
        [~c"a.txt", many],
        [~c"b.erl", one],
        [~c"c.txt", many]
      ],
      {:find_file, 3} => [
        [~c"a.txt", one, []],
        [~c"b.erl", one, rules],
        [~c"b.erl", one, []],
        [~c"missing", one, rules]
      ],
      {:find_source, 1} => [[many ++ ~c"/b.beam"], [one ++ ~c"/b.beam"], [many ++ ~c"/a.txt"]],
      {:find_source, 2} => [[~c"b.beam", many], [~c"b.beam", one], [~c"missing.beam", many]],
      {:find_source, 3} => [
        [~c"b.beam", many, source_rules],
        [~c"b.beam", one, source_rules],
        [~c"b.beam", one, []]
      ],
      {:fold_files, 5} =>
        for(
          path <- [one, many ++ ~c"/sub", charlist_dir ++ ~c"/empty", ~c"/missing_dir"],
          pattern <- [~c".*", ~c"^a", ~c"^b"],
          recursive? <- [true, false],
          do: [path, pattern, recursive?, MadeFun.build(2, {:args}), :none]
        ),
      {:is_dir, 1} => args,
      {:is_file, 1} => args,
      {:is_regular, 1} => args,
      {:last_modified, 1} => Enum.map(files ++ wrong_paths, &[&1]),
      {:wildcard, 1} => [[~c"*"] | Enum.map(patterns, &[charlist_dir ++ ~c"/" ++ &1])],
      {:wildcard, 2} =>
        for(
          pattern <- [~c"*", ~c"many/*", ~c"**", ~c"*/a.txt", ~c"many/.*", ~c"../files/one/*"],
          cwd <- [charlist_dir, dir, one],
          do: [pattern, cwd]
        )
    }
  end

  # Drawn paths rarely have separators, dots or a matching extension.
  defp filename_args do
    binaries = [
      "",
      ".",
      "..",
      "/",
      "///",
      ".hidden",
      ".hidden.txt",
      "/foo/.hidden",
      "file.",
      "file..txt",
      "file.tar.gz",
      "path.dir/file",
      "path//to//file.txt",
      "/path/to/./dir/../",
      "a:/msdev/include",
      "文件.txt",
      <<"path/to/", 255, 254, ".txt">>
    ]

    charlists = [~c"", ~c"/", ~c"///", ~c"/path/to/file.txt", ~c"path.dir//.hidden", ~c"文件.txt"]

    others = [
      :"path/to/file.txt",
      [~c"path/to/", ?f, "ile", :".txt"],
      [97 | :b],
      [97 | 98],
      123,
      <<5::size(3)>>
    ]

    paths = binaries ++ charlists ++ others

    extensions = [
      "",
      ".txt",
      ~c".txt",
      :".txt",
      "txt",
      ".tar.gz",
      ".hidden",
      <<255, 254, ".txt">>
    ]

    names = ["", "/", "local", "/local", "../local", ~c"local", ~c"/local", :local, <<255>>]

    one_path = [
      basename: 1,
      dirname: 1,
      extension: 1,
      flatten: 1,
      nativename: 1,
      pathtype: 1,
      rootname: 1,
      split: 1,
      validate: 1
    ]

    one_path
    |> args_of(Enum.map(paths, &[&1]))
    |> Map.merge(
      args_of([basename: 2, rootname: 2], for(path <- paths, ext <- extensions, do: [path, ext]))
    )
    |> Map.merge(
      args_of(
        [absname: 2, absname_join: 2, append: 2, join: 2],
        for(path <- paths, name <- names, do: [path, name])
      )
    )
    |> Map.put(
      {:join, 1},
      Enum.map(paths, &[[&1]]) ++
        [[["usr", "local", "/tmp", "file"]], [["", "", ""]], [[[["a"]], "b"]], [[:home, "user"]]] ++
        [[[~c"usr", ~c"local"]], [["usr", <<255>>, "bin"]], [[]]]
    )
  end

  # Drawn tuples rarely all have the key position or equal keys, drawn keys are rarely in the list,
  # and drawn lists are rarely of equal length, which zipwith/3 and zipwith3/4 need to return a value.
  defp lists_args do
    tuple_lists = [[{1, :a}], [{1, :a}, {2, :b}, {3, :c}], [{:a, 1, 2}, {:b, 3}]]
    equal_lists = [{[1], [:a], [2.5]}, {[1, 2, 3], [:a, :b, :c], ["x", "y", "z"]}]

    # The key is first, in the middle, last, missing or equal only by ==, among tuples that are too
    # short for the position and a term that isn't a tuple. The improper tail comes after a match, and
    # the last positions aren't valid.
    key_args =
      for(
        key <- [1, 2, 3, 4, 1.0, 3.0],
        tuples <- [[], [{1, :a}, {2, :b}, {3, :c}], [{1, :a}, {2, :b}, {2, :c} | :d]],
        do: [key, 1, tuples]
      ) ++
        for(
          key <- [:a, :b, :c, :d],
          do: [key, 2, [{:b}, {1, :a}, {}, :c, {2, :b}, {3}, {4, :c}]]
        ) ++
        for(position <- [0, 1.0], do: [1, position, [{1}]])

    key_args_with_tuple =
      [
        [1, 1, [{1}], :not_a_tuple]
        | Enum.map(key_args, fn [key, position, tuples] -> [key, position, tuples, {:new, 0}] end)
      ]

    many_pairs = Enum.map(1..60, &{rem(&1 * 37, 11), &1})

    # The second items tell tuples with equal keys apart, which keep their order. 1 and 1.0 are equal
    # keys too.
    keysort_tuples = [
      [],
      [{1, :a}],
      [:not_a_tuple],
      [{1, :a}, {1, :b}],
      [{1, :a}, {1.0, :b}, {1, :c}],
      [{1.0, :a}, {1, :b}, {0, :c}, {1.0, :d}],
      [{1, :a}, {2, :b}, {3, :c}, {4, :d}],
      [{4, :a}, {3, :b}, {2, :c}, {1, :d}],
      [{2, :a}, {1, :b}, {2, :c}, {1, :d}, {3, :e}, {2, :f}],
      [{"b", 1}, {[1], 2}, {%{a: 1}, 3}, {{1}, 4}, {:b, 5}, {2.5, 6}, {2, 7}, {[], 8}, {:a, 9}],
      many_pairs,
      Enum.sort(many_pairs),
      Enum.sort(many_pairs, :desc)
    ]

    keysort_args =
      for(position <- [1, 2], tuples <- keysort_tuples, do: [position, tuples]) ++
        [
          [0, []],
          [1.0, []],
          [1, :a],
          [1, [1 | 2]],
          [1, [1, 2 | 3]],
          [1, [{:a}, {:b} | {:c}]],
          [1, [{:a}, :b]],
          [1, [{:a}, {}]],
          [3, [{:a}]]
        ]

    %{
      {:concat, 1} => Enum.map(floats(), &[[&1]]),
      {:flatten, 1} => [[[1, [2, [], [3, [4]]], [[]], 5]], [[1 | 2]], [[1, [2, 3 | 4], 5]]],
      {:flatten, 2} => [
        [[1, [2, [3]]], [4, [5]]],
        [[], [1]],
        [[1, [2]], [3 | 4]],
        [[1 | 2], [3]]
      ],
      {:keydelete, 3} => key_args,
      {:keymap, 3} =>
        for(
          fun <- made_funs(1),
          position <- [1, 2],
          tuples <- tuple_lists,
          do: [fun, position, tuples]
        ),
      {:keyreplace, 4} => key_args_with_tuple,
      {:keysort, 2} => keysort_args,
      {:keystore, 4} => key_args_with_tuple,
      {:zipwith, 3} =>
        for(
          fun <- made_funs(2),
          {list1, list2, _list3} <- equal_lists,
          do: [fun, list1, list2]
        ),
      {:zipwith3, 4} =>
        for(
          fun <- made_funs(3),
          {list1, list2, list3} <- equal_lists,
          do: [fun, list1, list2, list3]
        )
    }
  end

  defp assert_pausable_code_runs_like_beam(source, calls, modules, tmp_dir) do
    binary = BytecodeRunner.compile_erlang(source)

    js_results =
      BytecodeRunner.run_js(binary, calls, tmp_dir,
        other_modules: Enum.map(modules, &object_code/1),
        pausable: :listed,
        timeout: 60_000
      )

    assert js_results == BytecodeRunner.run_beam(binary, calls)
  end

  # Runs the calls with callbacks that wait. Each called function has a version with the _through
  # suffix, whose first argument is the fun that every callback of the source calls with its result.
  # The waiting/2 function of the source gives it a fun that stops the process at each call.
  defp assert_waiting_code_runs_like_beam(source, calls, modules, tmp_dir) do
    waiting_calls =
      for {function, args} <- calls,
          # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
          do: {:waiting, [:"#{function}_through", args]}

    assert_pausable_code_runs_like_beam(source, waiting_calls, modules, tmp_dir)
  end

  # waiting/2 calls the function of the module with the args after a fun that returns its arg once
  # another process has sent it back. That process runs only when the calling one stops, so the answer
  # is never there before the receive, and a callback running as plain code raises.
  defp waiting_source(module) do
    """
    waiting(Function, Args) ->
        Echo = spawn(fun echo/0),
        Wait = fun(X) -> Echo ! {self(), X}, receive {Echo, Y} -> Y end end,
        try apply(#{module}, Function, [Wait | Args]) after Echo ! stop end.

    echo() ->
        receive
            {From, X} -> From ! {self(), X}, echo();
            stop -> ok
        end.
    """
  end

  defp callbacks_modules, do: [:binary, :erts_internal, :lists, :maps, :proplists, :sets]

  # replaced_matches/1: the matches the fun gets, also when its result isn't valid.
  defp callbacks_source do
    """
    -module(callbacks).
    -export([bad_filter/3, bad_map/2, failing/2, failing_through/3, filter/2, filter_term/1, filter_through/3, map/1, map_through/2,
             replace/2, replace_compiled/2, replace_raising/3, replace_through/3, replaced_matches/1, waiting/2]).

    filter(Version, List) -> filter_through(fun(X) -> X end, Version, List).
    map(Map) -> map_through(fun(X) -> X end, Map).
    replace(Subject, Options) -> replace_through(fun(X) -> X end, Subject, Options).

    filter_through(F, Version, List) -> sets:filter(fun(X) -> F(X rem 2 =:= 1) end, set(Version, List)).
    map_through(F, Map) -> maps:map(fun(Key, Value) -> F({Key, Value}) end, Map).
    replace_through(F, Subject, Options) ->
        binary:replace(Subject, <<"b">>, fun(Match) -> F(<<"[", Match/binary, "]">>) end, Options).

    failing(Function, Outcome) -> failing_through(fun(X) -> X end, Function, Outcome).

    failing_through(F, filter, Outcome) -> sets:filter(fun(X) -> outcome(F(X), Outcome) end, set(2, [1, 2]));
    failing_through(F, map, Outcome) -> maps:map(fun(Key, _) -> outcome(F(Key), Outcome) end, \#{1 => 2});
    failing_through(F, map_broken_iterator, Outcome) ->
        maps:map(fun(Key, _) -> outcome(F(Key), Outcome) end, {1, a, {2, b, abc}});
    failing_through(F, replace, Outcome) ->
        binary:replace(<<"abcb">>, <<"b">>, fun(Match) -> outcome(F(Match), Outcome) end, [global]).

    outcome(_, {result, Result}) -> Result;
    outcome(_, {Class, Reason}) -> erlang:raise(Class, Reason, []).

    filter_term(Term) -> sets:filter(fun(_) -> true end, Term).

    bad_filter(not_a_fun, Version, List) -> sets:filter(not_a_fun, set(Version, List));
    bad_filter(wrong_arity, Version, List) -> sets:filter(fun(X, _Y) -> X end, set(Version, List));
    bad_filter(bad_result, Version, List) -> sets:filter(fun(_X) -> maybe_not end, set(Version, List));
    bad_filter(raises, Version, List) -> sets:filter(fun(_X) -> error(my_reason) end, set(Version, List)).

    bad_map(not_a_fun, Map) -> maps:map(not_a_fun, Map);
    bad_map(wrong_arity, Map) -> maps:map(fun(X) -> X end, Map);
    bad_map(raises, Map) -> maps:map(fun(_Key, _Value) -> error(my_reason) end, Map).

    replace_compiled(Subject, Options) ->
        Pattern = binary:compile_pattern([<<"b">>, <<"ca">>]),
        binary:replace(Subject, Pattern, fun(Match) -> <<"[", Match/binary, "]">> end, Options).

    replace_raising(Class, Reason, Options) ->
        binary:replace(<<"abcb">>, <<"b">>, fun(_Match) -> erlang:raise(Class, Reason, []) end, Options).

    replaced_matches(Result) ->
        put(matches, []),
        Fun = fun(Match) -> put(matches, [Match | get(matches)]), Result end,
        Outcome = try binary:replace(<<"abcacb">>, [<<"b">>, <<"c">>], Fun, [global]) catch Class:Reason -> {Class, Reason} end,
        {Outcome, get(matches)}.

    set(Version, List) -> sets:from_list(List, [{version, Version}]).

    #{waiting_source("callbacks")}
    """
  end

  defp long_callbacks_calls do
    list = Enum.to_list(1..50_000)
    subject = String.duplicate("ab", 50_000)

    [
      filter: [1, list],
      filter: [2, list],
      map: [Map.new(list, &{&1, -&1})],
      replace: [subject, []],
      replace: [subject, [:global]],
      replace: [subject, [:global, insert_replaced: 1]],
      replace: [subject, [:global, scope: {50_000, 50_000}]]
    ]
  end

  defp lists_callbacks_source do
    """
    -module(lists_callbacks).
    -export([bad_fun/2, bad_result/2, filter/1, filter_through/2, flatmap/1, flatmap_through/2,
             map/1, map_through/2, mapfoldl/1, mapfoldl_through/2, sort/2, sort_through/3, waiting/2]).

    filter(List) -> filter_through(fun(X) -> X end, List).
    flatmap(List) -> flatmap_through(fun(X) -> X end, List).
    map(List) -> map_through(fun(X) -> X end, List).
    mapfoldl(List) -> mapfoldl_through(fun(X) -> X end, List).
    sort(Order, List) -> sort_through(fun(X) -> X end, Order, List).

    filter_through(F, List) -> lists:filter(fun(X) -> F(is_integer(X) andalso X rem 2 =:= 1) end, List).
    flatmap_through(F, List) -> lists:flatmap(fun(X) -> F(items(X)) end, List).
    map_through(F, List) -> lists:map(fun(X) -> F({X}) end, List).
    mapfoldl_through(F, List) -> lists:mapfoldl(fun(X, Acc) -> F({{X, Acc}, Acc + 1}) end, 0, List).
    sort_through(F, Order, List) -> lists:sort(fun(A, B) -> F(ordered(Order, A, B)) end, List).

    items(X) when is_integer(X), X rem 3 =:= 0 -> [];
    items(X) -> [X, {X}].

    ordered(ascending, A, B) -> A =< B;
    ordered(descending, A, B) -> A >= B;
    ordered(strict, A, B) -> A < B;
    ordered(always, _A, _B) -> true;
    ordered(never, _A, _B) -> false;
    ordered(inconsistent, A, B) -> erlang:phash2({A, B}, 2) =:= 0;
    ordered(by_parity, A, B) -> is_integer(A) andalso is_integer(B) andalso A rem 2 =< B rem 2.

    bad_fun(mapfoldl, List) -> lists:mapfoldl(fun(X) -> X end, 0, List);
    bad_fun(sort, List) -> lists:sort(not_a_fun, List);
    bad_fun(sort_arity, List) -> lists:sort(fun(X) -> X end, List);
    bad_fun(Function, List) -> lists:Function(fun(X, _Y) -> X end, List).

    bad_result(mapfoldl, List) -> lists:mapfoldl(fun(X, _Acc) -> X end, 0, List);
    bad_result(sort, List) -> lists:sort(fun(_A, _B) -> maybe_not end, List);
    bad_result(Function, List) -> lists:Function(fun(_X) -> maybe_not end, List).

    #{waiting_source("lists_callbacks")}
    """
  end

  defp long_lists_callbacks_calls do
    count = 50_000
    list = Enum.to_list(1..count)

    [
      filter: [list],
      flatmap: [list],
      map: [list],
      mapfoldl: [list],
      sort: [:ascending, list],
      sort: [:ascending, Enum.reverse(list)],
      sort: [:ascending, List.duplicate(1, count)],
      sort: [:ascending, scrambled(count)],
      sort: [:inconsistent, scrambled(count)]
    ]
  end

  defp object_code(module) do
    {^module, binary, _path} = :code.get_object_code(module)
    binary
  end

  # The numbers from 1 to the count in a fixed mixed-up order, each once, as 7,919 is a prime that
  # divides none of the counts used here.
  defp scrambled(count) do
    for index <- 1..count, do: rem(index * 7_919, count) + 1
  end

  # fetch/2 returns a value only for a key that is found, and the others call their fun only for one
  # that is found or that both sides share, which drawn keys almost never are.
  defp orddict_args do
    dict = [{1, :a}, {2, :b}, {3, :c}]
    other_dicts = [[{2, :d}], [{0, :d}, {1, :e}, {3, :f}, {4, :g}]]

    %{
      {:fetch, 2} => for(key <- [1, 2, 3], do: [key, dict]),
      {:merge, 3} =>
        for(
          fun <- made_funs(3),
          other <- other_dicts,
          args <- [[fun, dict, other], [fun, other, dict]],
          do: args
        ),
      {:update, 3} => for(fun <- made_funs(1), key <- [1, 2, 3], do: [key, fun, dict]),
      {:update, 4} => for(fun <- made_funs(1), key <- [1, 2, 3], do: [key, fun, :init, dict])
    }
  end

  # The specs can't build valid version 1 sets, so these are built on the BEAM. The largest one has
  # more than the 16 buckets a set starts with.
  defp sets_args do
    sets =
      for list <- [[], [1, :a, "x"], Enum.to_list(1..100)], do: :sets.from_list(list, version: 1)

    [filter: 2, filtermap: 2, map: 2]
    |> args_of(for(fun <- made_funs(1), set <- sets, do: [fun, set]))
    |> Map.put({:fold, 3}, for(fun <- made_funs(2), set <- sets, do: [fun, :acc, set]))
    |> Map.merge(args_of([add_element: 2, del_element: 2, is_element: 2], element_set_args()))
  end

  # A version 1 set keeps an element in the bucket its erlang:phash/2 picks, so a wrong hash on the
  # client changes the set or misses the element. The 100 integers give the sets enough buckets that
  # two hashes rarely pick the same one.
  defp element_set_args do
    elements = set_elements()
    integers = Enum.to_list(1..100)

    sets = for list <- [[], integers, integers ++ elements], do: :sets.from_list(list, version: 1)

    # Adding to the first one splits a bucket, and deleting from the second one merges two.
    full_set =
      1..80
      |> Enum.to_list()
      |> :sets.from_list(version: 1)

    split_set = :sets.add_element(81, full_set)
    sparse_set = Enum.reduce(52..81, split_set, &:sets.del_element/2)

    for(element <- elements, set <- sets, do: [element, set]) ++
      for(element <- [1, :new], set <- [full_set, sparse_set], do: [element, set])
  end

  # Elements of every type the harness can encode.
  defp set_elements do
    [
      :a,
      :é,
      :日本,
      0,
      -5,
      2 ** 27,
      2 ** 64,
      -(2 ** 100),
      1.5,
      -0.0,
      "",
      "abc",
      <<255, 0, 1>>,
      <<5::3>>,
      [],
      [1, 2],
      [1, :a, "x"],
      [1 | 2],
      [:a | :b],
      {},
      {1, {:a, 2.5}},
      %{},
      %{1 => :a, b: [2]},
      Map.new(1..40, &{&1, &1}),
      &Enum.map/2,
      &:lists.map/2
    ] ++ made_funs(1) ++ native_records()
  end

  # With at most one field, since the hash of more depends on the order the VM first saw their names.
  if NativeRecord.supported?() do
    defp native_records do
      [
        NativeRecord.from_parts(:nr, :empty, true, []),
        NativeRecord.from_parts(:nr, :point, true, x: 1),
        NativeRecord.from_parts(:nr, :point, false, x: 1)
      ]
    end
  else
    defp native_records, do: []
  end

  # The functions taking a key or two maps call their fun only for a key that is found or shared too.
  defp maps_args do
    map = %{1 => :a, 2 => :b, 3 => :c}

    # merge_with/3 and intersect_with/3 go through the smaller map, and each swaps the fun's args for
    # one of the two size orders, so each pair comes in both.
    with_maps =
      for fun <- made_funs(3),
          other <- [%{2 => :d}, %{0 => :d, 1 => :e, 3 => :f, 4 => :g}],
          args <- [[fun, map, other], [fun, other, map]],
          do: args

    # What the functions check before they call the fun.
    bad_with_maps = [
      [:abc, map, map],
      [&:lists.map/2, map, map],
      [&:lists.foldl/3, :abc, map],
      [&:lists.foldl/3, map, :abc],
      [:abc, :abc, :abc]
    ]

    iterators = [
      :none,
      [0 | map],
      [0 | %{}],
      [[1, 2, 3] | map],
      [[3, 1, 2] | map],
      # names a missing key
      [[1, 4] | map],
      {1, :a, {2, :b, [0 | %{3 => :c}]}},
      {1, :a, {2, :b, [[3] | map]}},
      {1, :a, {2, :b, :none}},
      # broken at the end
      {1, :a, {2, :b, :abc}},
      {1, 2, 3},
      [1 | 2],
      :abc
    ]

    %{
      {:fold, 3} =>
        [[:abc, 0, map], [&:lists.map/2, 0, map], [:abc, 0, :abc]] ++
          for(fun <- made_funs(3), term <- [map | iterators], do: [fun, :acc, term]),
      {:get, 3} => [[2, map, :default], [4, map, :default], [2, :abc, :default]],
      {:intersect, 2} => [
        [map, %{2 => :d}],
        [%{2 => :d}, map],
        [map, %{0 => :d, 1 => :e, 3 => :f, 4 => :g}],
        [map, %{4 => :d}],
        [map, %{}],
        [map, :abc],
        [:abc, map],
        [:abc, :abc]
      ],
      {:intersect_with, 3} => with_maps ++ bad_with_maps,
      {:is_iterator_valid, 1} => Enum.map(iterators, &[&1]),
      {:iterator, 1} => [[map], [:abc]],
      {:map, 2} => for(fun <- made_funs(2), term <- [map | iterators], do: [fun, term]),
      {:merge_with, 3} => with_maps ++ bad_with_maps,
      {:next, 1} => Enum.map(iterators, &[&1]),
      {:to_list, 1} => Enum.map([map | iterators], &[&1]),
      {:update_with, 3} => for(fun <- made_funs(1), key <- [1, 2, 3], do: [key, fun, map]),
      {:update_with, 4} => for(fun <- made_funs(1), key <- [1, 2, 3], do: [key, fun, :init, map])
    }
  end

  # concat/1 writes a float with float_to_list/1, whose text has to match the BEAM's digit for
  # digit: random bits, floats written with 1 to 17 digits, and integers over a power of two, some
  # of which lie exactly halfway between two 21-digit numbers.

  @floats_per_kind 100

  @floats_seed 2529

  defp floats do
    rand = :rand.seed_s(:exsss, @floats_seed)

    {floats, _rand} =
      Enum.flat_map_reduce([&bits_float/1, &digits_float/1, &tie_float/1], rand, fn kind, rand ->
        Enum.map_reduce(1..@floats_per_kind, rand, fn _index, rand -> kind.(rand) end)
      end)

    [0.0, -0.0, 5.0e-324, 1.797_693_134_862_315_7e308] ++ floats
  end

  # Any finite float: the exponent bits stay below 2047, which infinity and NaN use.
  defp bits_float(rand) do
    {[sign, exponent, fraction], rand} = uniform([0..1, 0..2046, 0..(2 ** 52 - 1)], rand)
    <<float::float>> = <<sign::1, exponent::11, fraction::52>>

    {float, rand}
  end

  defp digits_float(rand) do
    {[digits, dropped_digits, exponent], rand} =
      uniform([(10 ** 16)..(10 ** 17 - 1), 0..16, -30..30], rand)

    {String.to_float("#{div(digits, 10 ** dropped_digits)}.0e#{exponent}"), rand}
  end

  defp tie_float(rand) do
    {[integer, power], rand} = uniform([1..(2 ** 53), 1..16], rand)

    {integer / 2 ** power, rand}
  end

  # A random integer from each range.
  defp uniform(ranges, rand) do
    Enum.map_reduce(ranges, rand, fn min..max//1, rand ->
      {value, rand} = :rand.uniform_s(max - min + 1, rand)

      {min + value - 1, rand}
    end)
  end

  # The specs can't build valid trees and sets, so these are built on the BEAM. Their keys are
  # 2, 4, .., 2n, so the odd probe keys fall between them, 4.0 compares equal to 4 and :a is
  # greater than every number. Skipped functions keep their args for when they compile.

  @sizes [0, 1, 2, 5, 8]

  @probe_keys [0, 1, 2, 3, 4, 4.0, 9, 16, 17, :a]

  @orders [:ordered, :reversed]

  defp gb_trees_args do
    trees =
      Enum.map(@sizes, fn size ->
        :gb_trees.from_orddict(for key <- 1..size//1, do: {2 * key, key})
      end)

    key_value_tree = for tree <- trees, key <- @probe_keys, do: [key, :value, tree]

    [enter: 3, insert: 3, update: 3]
    |> args_of(key_value_tree)
    |> Map.put({:map, 2}, for(fun <- made_funs(2), tree <- trees, do: [fun, tree]))
    |> Map.merge(
      gb_args(
        :gb_trees,
        trees,
        [
          balance: 1,
          is_empty: 1,
          iterator: 1,
          keys: 1,
          largest: 1,
          size: 1,
          smallest: 1,
          take_largest: 1,
          take_smallest: 1,
          to_list: 1,
          values: 1
        ],
        delete: 2,
        delete_any: 2,
        get: 2,
        is_defined: 2,
        iterator_from: 2,
        larger: 2,
        lookup: 2,
        smaller: 2,
        take: 2,
        take_any: 2
      )
    )
  end

  defp gb_sets_args do
    sets =
      Enum.map(@sizes, &:gb_sets.from_ordset(for key <- 1..&1//1, do: 2 * key)) ++
        [:gb_sets.from_ordset([1, 2, 3]), :gb_sets.from_ordset([3, 5, 7, 9])]

    set_set = for set1 <- sets, set2 <- sets, do: [set1, set2]
    set_list = [[sets] | Enum.map(set_set, &[&1])]

    [
      difference: 2,
      intersection: 2,
      is_disjoint: 2,
      is_equal: 2,
      is_subset: 2,
      subtract: 2,
      union: 2
    ]
    |> args_of(set_set)
    |> Map.merge(
      args_of(
        [filter: 2, filtermap: 2, map: 2],
        for(fun <- made_funs(1), set <- sets, do: [fun, set])
      )
    )
    |> Map.put({:fold, 3}, for(fun <- made_funs(2), set <- sets, do: [fun, :acc, set]))
    |> Map.merge(args_of([intersection: 1, union: 1], set_list))
    |> Map.merge(
      gb_args(
        :gb_sets,
        sets,
        [
          balance: 1,
          is_empty: 1,
          is_set: 1,
          iterator: 1,
          largest: 1,
          size: 1,
          smallest: 1,
          take_largest: 1,
          take_smallest: 1,
          to_list: 1
        ],
        add: 2,
        add_element: 2,
        del_element: 2,
        delete: 2,
        delete_any: 2,
        insert: 2,
        is_element: 2,
        is_member: 2,
        iterator_from: 2,
        larger: 2,
        smaller: 2
      )
    )
  end

  # The args gb_trees and gb_sets functions take alike: a tree or set alone, a key and a tree or
  # set, and the iterator functions' args.
  defp gb_args(module, containers, container_functions, key_functions) do
    key_container = for container <- containers, key <- @probe_keys, do: [key, container]
    iterators = gb_iterators(module, containers)

    container_functions
    |> args_of(Enum.map(containers, &[&1]))
    |> Map.merge(args_of(key_functions, key_container))
    |> Map.merge(%{
      {:iterator, 2} => for(container <- containers, order <- @orders, do: [container, order]),
      {:iterator_from, 3} =>
        for([key, container] <- key_container, order <- @orders, do: [key, container, order]),
      {:next, 1} => Enum.map(iterators, &[&1])
    })
  end

  # Iterators over each tree or set, both ways, from the start and from 3, and each one a step on.
  defp gb_iterators(module, containers) do
    iterators =
      Enum.flat_map(containers, fn container ->
        [
          module.iterator(container),
          module.iterator(container, :reversed),
          module.iterator_from(3, container),
          module.iterator_from(3, container, :reversed)
        ]
      end)

    iterators ++ Enum.flat_map(iterators, &next_iterator(module, &1))
  end

  # The iterator one step on, or none at the end.
  defp next_iterator(module, iterator) do
    case module.next(iterator) do
      :none -> []
      next -> [elem(next, tuple_size(next) - 1)]
    end
  end

  # The fixed funs the hand-picked args use: one returning its args, a predicate, one for filtermap/2,
  # one that raises for some args and one that always raises.
  defp made_funs(arity) do
    Enum.map(
      [
        {:args},
        {{:value, true}, {:value, false}},
        {{:value, true}, {:value, {true, :new}}, {:value, false}},
        {{:value, true}, {:raise, :error}},
        {{:raise, :error}}
      ],
      &MadeFun.build(arity, &1)
    )
  end

  # An array is a reference, which no arg can be, so sub/3 and sub_get/3 only raise.
  defp atomics_args do
    %{
      {:new, 2} => [
        [1, []],
        [10, [signed: true]],
        [10, [signed: false]],
        [1, [signed: false, signed: true]],
        [0, []],
        [-1, []],
        [:abc, []],
        [2 ** 61, []],
        [2 ** 64, []],
        [1, [signed: :abc]],
        [1, [:signed]],
        [1, :abc],
        [1, [{:signed, true} | :abc]]
      ],
      {:sub, 3} => [[:not_ref, 1, 1], [:not_ref, 1, :abc]],
      {:sub_get, 3} => [[:not_ref, 1, 1], [:not_ref, 1, :abc]]
    }
  end

  # An array is a tuple with a reference, which no arg can be, so all but new/2 only raise.
  defp counters_args do
    %{
      {:add, 3} => [[:not_ref, 1, 1], [:not_ref, 1, :abc]],
      {:get, 2} => [[:not_ref, 1], [:not_ref, :abc]],
      {:info, 1} => [[:not_ref]],
      {:new, 2} => [
        [1, []],
        [10, [:atomics]],
        [1, [:write_concurrency]],
        [17, [:write_concurrency]],
        [0, []],
        [-1, [:atomics]],
        [0, [:write_concurrency]],
        [:abc, []],
        [:abc, [:write_concurrency]],
        [2 ** 61, []],
        [2 ** 64, [:atomics]],
        [2 ** 59, [:write_concurrency]],
        [2 ** 64, [:write_concurrency]],
        [1, [:abc]],
        [1, [:atomics, :write_concurrency]],
        [1, :abc]
      ],
      {:put, 3} => [[:not_ref, 1, 1], [:not_ref, 1, :abc]],
      {:sub, 3} => [[:not_ref, 1, 1], [:not_ref, 1, :abc]]
    }
  end

  # A state is a reference, which no arg can be, so these only raise.
  defp crypto_args do
    %{
      {:crypto_final, 1} => [[:not_state]],
      {:crypto_get_data, 1} => [[:not_state]],
      {:crypto_update, 2} => [[:not_state, "abc"]],
      {:hash_final, 1} => [[:not_state]],
      {:hash_update, 2} => [[:not_state, "abc"]]
    }
  end

  defp crypto_algorithm_args do
    key = Base.decode16!("2B7E151628AED2A6ABF7158809CF4F3C")
    iv = Base.decode16!("F0F1F2F3F4F5F6F7F8F9FAFBFCFDFEFF")
    data = [iv, "0123456789", ["abcdef"]]
    hashes = [:sha224, :sha256, :sha384, :sha512, :bad]
    hash_inputs = ["", [], data, [?a, ["b" | "c"]], :bad]

    # A key for each size the aliases pick the cipher by, and keys that aren't iodata.
    alias_keys = [key, key <> binary_part(iv, 0, 8), key <> iv, :abc, <<5::3>>]

    ciphers = [
      :aes_128_ctr,
      :aes_128_ecb,
      :aes_192_ctr,
      :aes_192_ecb,
      :aes_256_ctr,
      :aes_256_ecb,
      :bad
    ]

    %{
      {:cipher_info, 1} => Enum.map(ciphers, &[&1]),
      {:crypto_init, 3} => [
        [:aes_128_ecb, key, true],
        [:aes_ecb, key, [encrypt: false]],
        [:aes_128_ecb, "short", true],
        [:aes_128_ecb, key, :bad]
      ],
      {:crypto_init, 4} => [
        [:aes_128_ctr, key, iv, true],
        [:aes_ctr, key, iv, []],
        [:aes_128_ctr, "short", iv, true],
        [:aes_128_ctr, key, "short", true],
        [:aes_128_ctr, key, iv, :bad]
      ],
      {:crypto_one_time, 4} => [
        [:aes_128_ecb, key, data, true],
        [:aes_256_ecb, [key, iv], data, false],
        [:aes_128_ecb, key, "abc", [encrypt: true, padding: :none]],
        [:aes_128_ecb, "short", data, true],
        [:aes_128_ecb, key, :bad, true]
        | for(alias_key <- alias_keys, do: [:aes_ecb, alias_key, data, true])
      ],
      {:crypto_one_time, 5} => [
        [:aes_128_ctr, key, iv, data, true],
        [:aes_256_ctr, [key, iv], iv, "abc", false],
        [:aes_128_ctr, key, "short", data, true],
        [:bad, key, iv, data, true]
        | for(alias_key <- alias_keys, do: [:aes_ctr, alias_key, iv, data, true])
      ],
      {:hash, 2} => for(type <- hashes, input <- hash_inputs, do: [type, input]),
      {:hash_init, 1} => Enum.map(hashes, &[&1])
    }
  end

  # The errors of these functions name a line of hash.c, and the ports give the one of OTP 29.2. Patches
  # move the lines within a release too (28.5.0.9 has those of 29.2, and 29.1 doesn't), so this looks
  # at a line the BEAM gives, not at its version.
  defp crypto_line_known(functions) do
    {:badarg, {~c"hash.c", line}, _message} = catch_error(:crypto.hash(:bad, ""))

    if line == 119,
      do: %{},
      else: Map.new(functions, &{&1, "by design"})
  end

  defp assert_only_crypto_lines_differ(run, line_known) do
    assert Enum.all?(run.known, fn {{name, args}, beam_result, js_result} ->
             not is_map_key(line_known, {name, length(args)}) or
               without_c_line(beam_result) == without_c_line(js_result)
           end)
  end

  defp without_c_line({:error, kind, {tag, {file, _line}, message}}),
    do: {:error, kind, {tag, file, message}}

  # Drawn strings are rarely URIs with a scheme, an authority or a port, or have percent-encoded bytes.
  defp uri_string_args do
    uris = [
      "",
      "foo://user@example.com:8042/over/there?name=ferret#nose",
      "http://www.example.com",
      "http://example.com:/path",
      "http://example.com:0/path",
      "HTTP://EXAMPLE.com:80/a/./b/../%7euser?q=%c3%b6",
      "http://192.168.0.1/path",
      "http://[2001:db8::1]:8080/path",
      "http://[::ffff:1.2.3.4]",
      "http://user:password@example.com/path@with@at",
      "http://h/p?x?y",
      "http://example.com?",
      "http://example.com#",
      "/path?query=value#section",
      "../g",
      "?query=value",
      "#fragment",
      "//:80",
      "foo:",
      "mailto:john@example.com",
      "file:///path/to/file.txt",
      "http://[::1",
      "http://[::1/path",
      "http://[::1]a:80/p",
      "http://[::1]ax",
      "http://[::1]x/path",
      "http://u@[::1]@x",
      "http://u@h:abc",
      "http://u@h/p#f#x",
      "http://example.com:8080abc/path",
      "http://h:é",
      "http://h/é?é#é",
      "http://h/p#f#x",
      "http://h/%zz%F6",
      "//a@b@c/path",
      "//h:123456/p",
      "//h:123456/p#a#b"
    ]

    charlists = Enum.map(uris, &String.to_charlist/1)
    nested = ["foo://user@ex", ~c"ample.com:8042", [~c"/over/there?name=ferret"], "#nose"]
    invalid = [<<255>>, "http://h/" <> <<255>>, 123, <<5::size(3)>>, [:a], [-1], [97, 0xD800, 98]]
    strings = [nested | uris ++ charlists ++ invalid]

    maps = for uri <- uris ++ charlists, map = :uri_string.parse(uri), is_map(map), do: map

    invalid_maps = [
      # Two bad parts that the BEAM and the client visit in another order, so the :known entries don't
      # depend on the seed.
      %{fragment: <<255>>, path: <<254>>},
      %{},
      %{path: "a", port: 80},
      %{host: "h", path: "a"},
      %{path: "//a"},
      %{host: "h", path: "", port: -1, scheme: "http"},
      %{host: "h", path: "", scheme: "1http"}
    ]

    uris_and_maps = strings ++ maps ++ invalid_maps

    references = [
      "",
      "g",
      "./g/",
      "../../g",
      "/g",
      "//g",
      "?y",
      "#s",
      "g:h",
      ~c"../g;x?y#s",
      %{path: "g"}
    ]

    bases = [
      "http://a/b/c/d;p?q",
      ~c"http://a/b/c/d;p?q",
      "http://a",
      "/b",
      %{scheme: "http", host: "a", path: "/b"}
    ]

    resolve = for reference <- references, base <- bases, do: [reference, base]

    queries = [
      "foo+bar=1&city=%C3%B6rebro",
      ~c"foo+bar=1&city=%C3%B6rebro",
      "a&b=&c=1;d=2",
      "city=%26%2326481%3B%26%2320140%3B",
      "a=%zz",
      "a=%F6",
      "a=1=2"
    ]

    query_lists = [
      [{"foo bar", "1"}, {"city", "örebro"}],
      [{~c"foo bar", ~c"1"}, {~c"city", ~c"東京"}],
      [{"key", true}, {~c"a&b", "=;"}],
      [{"key", <<255>>}]
    ]

    data = [
      "SomeId/04",
      ~c"SomeId/04",
      "örebro",
      ~c"örebro",
      "SomeId%2F04",
      ~c"%C3%B6",
      "%F6",
      "%2"
    ]

    transcoded = [
      "foo%C3%B6bar",
      ~c"foo%C3%B6bar",
      "foo%F6bar",
      ~c"foo%F6bar",
      "foo%00%00%00%F6bar"
    ]

    %{
      {:parse, 1} => Enum.map(strings, &[&1]),
      {:normalize, 1} => Enum.map(uris_and_maps, &[&1]),
      {:normalize, 2} => Enum.map(uris_and_maps, &[&1, [:return_map]]),
      {:recompose, 1} => Enum.map(maps ++ invalid_maps, &[&1]),
      {:resolve, 2} => resolve,
      {:resolve, 3} => for([reference, base] <- resolve, do: [reference, base, [:return_map]]),
      {:percent_decode, 1} => Enum.map(uris_and_maps ++ data, &[&1]),
      {:dissect_query, 1} => Enum.map(queries, &[&1]),
      {:compose_query, 1} => Enum.map(query_lists, &[&1]),
      {:compose_query, 2} =>
        for(list <- query_lists, encoding <- [:utf8, :latin1], do: [list, [encoding: encoding]]),
      {:quote, 1} => Enum.map(data, &[&1]),
      {:quote, 2} => Enum.map(data, &[&1, ~c"/"]),
      {:unquote, 1} => Enum.map(data, &[&1]),
      {:transcode, 2} =>
        for(
          string <- transcoded,
          in_encoding <- [:utf8, :latin1, :utf32],
          out_encoding <- [:utf8, :latin1, :utf32],
          do: [string, [in_encoding: in_encoding, out_encoding: out_encoding]]
        )
    }
  end

  # A raised error, or a returned error tuple.
  defp error_result?({:error, _kind, _reason}), do: true

  defp error_result?({:ok, {:error, _reason}}), do: true

  defp error_result?({:ok, {:error, _reason, _details}}), do: true

  defp error_result?(_result), do: false

  defp args_of(functions, args), do: Map.new(functions, &{&1, args})

  # Skip list entries for functions OTP 28 doesn't have, like gb_trees:from_list/1.
  defp otp_29_only(entries) do
    if String.to_integer(System.otp_release()) >= 29, do: entries, else: []
  end
end
