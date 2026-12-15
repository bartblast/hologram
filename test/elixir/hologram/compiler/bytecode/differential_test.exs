defmodule Hologram.Compiler.Bytecode.DifferentialTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  @moduletag :tmp_dir

  # Each module's :skipped list names the exported functions the run may skip, one per line and
  # sorted, so that a PR making a function compile removes its line. A function with no passing
  # call is skipped too, like one whose every call reaches a function the client lacks. C
  # functions are always skipped and never listed. Each comment names everything the function
  # waits on.

  test ":lists", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(:lists, tmp_dir,
      skipped: [
        # takes a fun (#2437) and can't compile call_fun2 yet
        all: 2,
        # takes a fun (#2437) and can't compile call_fun2 yet
        any: 2,
        # can't compile make_fun3 yet
        concat: 1,
        # takes a fun (#2437) and can't compile call_fun2 yet
        dropwhile: 2,
        # takes a fun (#2437) and can't compile call_fun2 yet
        filter: 2,
        # takes a fun (#2437) and can't compile call_fun2 yet
        filtermap: 2,
        # takes a fun (#2437) and can't compile call_fun2 yet
        flatmap: 2,
        # takes a fun (#2437) and can't compile call_fun2 yet
        foldl: 3,
        # takes a fun (#2437) and can't compile call_fun2 yet
        foldr: 3,
        # takes a fun (#2437) and can't compile call_fun2 yet
        foreach: 2,
        # takes a fun (#2437) and can't compile call_fun yet
        keymap: 3,
        # can't compile case_end yet
        keysort: 2,
        # takes a fun (#2437) and can't compile call_fun2 yet
        map: 2,
        # takes a fun (#2437) and can't compile call_fun2 yet
        mapfoldl: 3,
        # takes a fun (#2437) and can't compile call_fun2 yet
        mapfoldr: 3,
        # takes a fun (#2437) and can't compile call_fun2 yet
        merge: 3,
        # takes a fun (#2437) and can't compile call_fun2 yet
        partition: 2,
        # takes a fun (#2437) and can't compile call_fun2 yet
        rmerge: 3,
        # takes a fun (#2437) and can't compile call_fun2 yet
        rumerge: 3,
        # takes a fun (#2437) and can't compile call_fun2 yet
        search: 2,
        # takes a fun (#2437) and can't compile call_fun yet
        sort: 2,
        # takes a fun (#2437) and can't compile call_fun2 yet
        splitwith: 2,
        # takes a fun (#2437) and can't compile call_fun2 yet
        takewhile: 2,
        # can't compile case_end yet
        ukeysort: 2,
        # takes a fun (#2437) and can't compile call_fun2 yet
        umerge: 3,
        # takes a fun (#2437) and can't compile call_fun2 yet
        uniq: 2,
        # takes a fun (#2437) and can't compile call_fun2 yet
        usort: 2,
        # takes a fun (#2437) and can't compile call_fun2 yet
        zf: 2,
        # takes a fun (#2437) and can't compile call_fun yet
        zipwith: 3,
        # takes a fun (#2437) and can't compile call_fun yet
        zipwith: 4,
        # takes a fun (#2437) and can't compile call_fun yet
        zipwith3: 4,
        # takes a fun (#2437) and can't compile call_fun yet
        zipwith3: 5
      ]
    )
  end

  test ":ordsets", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(:ordsets, tmp_dir,
      skipped: [
        # takes a fun (#2437)
        filter: 2,
        # takes a fun (#2437)
        filtermap: 2,
        # takes a fun (#2437)
        fold: 3,
        # every call reaches lists:usort/1, which the client lacks
        from_list: 1,
        # takes a fun (#2437)
        map: 2,
        # every call reaches lists:umerge/1, which the client lacks
        union: 1
      ]
    )
  end

  test ":orddict", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(:orddict, tmp_dir,
      skipped: [
        # takes a fun (#2437) and can't compile call_fun yet
        filter: 2,
        # takes a fun (#2437) and can't compile call_fun yet
        fold: 3,
        # takes a fun (#2437) and can't compile call_fun yet
        map: 2,
        # takes a fun (#2437) and can't compile call_fun yet
        merge: 3,
        # takes a fun (#2437) and can't compile call_fun yet
        update: 3,
        # takes a fun (#2437) and can't compile call_fun yet
        update: 4
      ]
    )
  end

  test ":proplists", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(:proplists, tmp_dir,
      # maps:to_list/1 lists a map's entries in insertion order on the client
      known: %{{:from_map, 1} => "#2269"},
      skipped: [
        # every call reaches sets:new/0, which the client lacks
        get_keys: 1,
        # can't compile make_fun3 yet
        to_map: 1,
        # can't compile make_fun3 yet
        to_map: 2
      ]
    )
  end

  test ":sets", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(:sets, tmp_dir,
      skipped: [
        # can't compile case_end yet
        add_element: 2,
        # takes a fun (#2437) and can't compile call_fun2 yet
        filter: 2,
        # takes a fun (#2437) and can't compile make_fun3 yet
        filtermap: 2,
        # takes a fun (#2437) and can't compile call_fun2 yet
        fold: 3,
        # can't compile make_fun3 yet
        from_list: 2,
        # can't compile make_fun3 yet
        intersection: 1,
        # can't compile make_fun3 yet
        intersection: 2,
        # can't compile make_fun3 yet
        is_disjoint: 2,
        # can't compile make_fun3 yet
        is_equal: 2,
        # can't compile make_fun3 yet
        is_subset: 2,
        # takes a fun (#2437) and can't compile make_fun3 yet
        map: 2,
        # can't compile case_end yet
        new: 1,
        # can't compile make_fun3 yet
        subtract: 2,
        # can't compile make_fun3 yet
        to_list: 1,
        # can't compile make_fun3 yet
        union: 1,
        # can't compile make_fun3 yet
        union: 2
      ]
    )
  end

  test ":maps", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(:maps, tmp_dir,
      skipped: [
        # takes a fun (#2437) and can't compile try yet
        filter: 2,
        # takes a fun (#2437) and can't compile try yet
        filtermap: 2,
        # takes a fun (#2437) and can't compile try yet
        fold: 3,
        # takes a fun (#2437) and can't compile try yet
        foreach: 2,
        # takes a fun (#2437) and can't compile try yet
        groups_from_list: 2,
        # takes a fun (#2437) and can't compile try yet
        groups_from_list: 3,
        # can't compile make_fun3 yet
        intersect: 2,
        # takes a fun (#2437) and can't compile make_fun3 yet
        intersect_with: 3,
        # can't compile try yet
        is_iterator_valid: 1,
        # can't compile make_fun3 yet
        iterator: 1,
        # takes a fun as its order (#2437) and can't compile make_fun3 yet
        iterator: 2,
        # takes a fun (#2437) and can't compile try yet
        map: 2,
        # takes a fun (#2437) and can't compile make_fun3 yet
        merge_with: 3,
        # can't compile try yet
        next: 1,
        # can't compile try yet
        to_list: 1,
        # takes a fun (#2437) and can't compile call_fun2 yet
        update_with: 3,
        # takes a fun (#2437) and can't compile call_fun2 yet
        update_with: 4,
        # can't compile a literal external fun yet
        without: 2
      ]
    )
  end

  test ":gb_trees", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(:gb_trees, tmp_dir,
      args: gb_trees_args(),
      skipped:
        [
          # can't compile badmatch yet
          balance: 1,
          # can't compile badmatch yet
          enter: 3,
          # can't compile badmatch yet
          from_orddict: 1,
          # can't compile badmatch yet
          insert: 3,
          # takes a fun (#2437) and can't compile call_fun2 yet
          map: 2
        ] ++
          otp_29_only(
            # can't compile badmatch yet
            from_list: 1
          )
    )
  end

  test ":gb_sets", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(:gb_sets, tmp_dir,
      args: gb_sets_args(),
      skipped: [
        # can't compile badmatch yet
        add: 2,
        # can't compile badmatch yet
        add_element: 2,
        # can't compile badmatch yet
        balance: 1,
        # can't compile badmatch yet
        difference: 2,
        # takes a fun (#2437) and can't compile call_fun2 yet
        filter: 2,
        # takes a fun (#2437) and can't compile call_fun2 yet
        filtermap: 2,
        # takes a fun (#2437) and can't compile call_fun2 yet
        fold: 3,
        # can't compile badmatch yet
        from_list: 1,
        # can't compile badmatch yet
        from_ordset: 1,
        # can't compile badmatch yet
        insert: 2,
        # can't compile badmatch yet
        intersection: 1,
        # can't compile badmatch yet
        intersection: 2,
        # can't compile try yet
        is_equal: 2,
        # takes a fun (#2437) and can't compile call_fun2 yet
        map: 2,
        # can't compile badmatch yet
        subtract: 2,
        # can't compile badmatch yet
        union: 1,
        # can't compile badmatch yet
        union: 2
      ]
    )
  end

  test ":queue", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(:queue, tmp_dir,
      skipped: [
        # takes a fun (#2437)
        all: 2,
        # takes a fun (#2437)
        any: 2,
        # can't compile badmatch yet
        delete: 2,
        # can't compile badmatch yet
        delete_r: 2,
        # takes a fun (#2437) and can't compile badmatch yet
        delete_with: 2,
        # takes a fun (#2437) and can't compile badmatch yet
        delete_with_r: 2,
        # can't compile badmatch yet
        drop: 1,
        # can't compile badmatch yet
        drop_r: 1,
        # takes a fun (#2437) and can't compile badmatch yet
        filter: 2,
        # takes a fun (#2437) and can't compile badmatch yet
        filtermap: 2,
        # takes a fun (#2437)
        fold: 3,
        # can't compile badmatch yet
        from_list: 1,
        # can't compile badmatch yet
        init: 1,
        # can't compile badmatch yet
        lait: 1,
        # can't compile badmatch yet
        liat: 1,
        # can't compile badmatch yet
        out: 1,
        # can't compile badmatch yet
        out_r: 1,
        # can't compile badmatch yet
        split: 2,
        # can't compile badmatch yet
        tail: 1
      ]
    )
  end

  # The specs can't build valid trees and sets, so these are built on the BEAM. Their keys are
  # 2, 4, .., 2n, so the odd probe keys fall between them, 4.0 compares equal to 4 and :a is
  # greater than every number. Functions taking a fun get none, and skipped functions keep their
  # args for when they compile.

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

  defp args_of(functions, args), do: Map.new(functions, &{&1, args})

  # Skip list entries for functions OTP 28 doesn't have, like gb_trees:from_list/1.
  defp otp_29_only(entries) do
    if String.to_integer(System.otp_release()) >= 29, do: entries, else: []
  end
end
