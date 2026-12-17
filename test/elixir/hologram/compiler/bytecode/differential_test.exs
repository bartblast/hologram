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
      args: %{{:concat, 1} => Enum.map(floats(), &[[&1]])},
      skipped: [
        # takes a fun (#2437)
        all: 2,
        # takes a fun (#2437)
        any: 2,
        # takes a fun (#2437)
        dropwhile: 2,
        # takes a fun (#2437)
        filter: 2,
        # takes a fun (#2437)
        filtermap: 2,
        # takes a fun (#2437)
        flatmap: 2,
        # takes a fun (#2437)
        foldl: 3,
        # takes a fun (#2437)
        foldr: 3,
        # takes a fun (#2437)
        foreach: 2,
        # takes a fun (#2437)
        keymap: 3,
        # takes a fun (#2437)
        map: 2,
        # takes a fun (#2437)
        mapfoldl: 3,
        # takes a fun (#2437)
        mapfoldr: 3,
        # takes a fun (#2437)
        merge: 3,
        # takes a fun (#2437)
        partition: 2,
        # takes a fun (#2437)
        rmerge: 3,
        # takes a fun (#2437)
        rumerge: 3,
        # takes a fun (#2437)
        search: 2,
        # takes a fun (#2437)
        sort: 2,
        # takes a fun (#2437)
        splitwith: 2,
        # takes a fun (#2437)
        takewhile: 2,
        # takes a fun (#2437)
        umerge: 3,
        # takes a fun (#2437)
        uniq: 2,
        # takes a fun (#2437)
        usort: 2,
        # takes a fun (#2437)
        zf: 2,
        # takes a fun (#2437)
        zipwith: 3,
        # takes a fun (#2437)
        zipwith: 4,
        # takes a fun (#2437)
        zipwith3: 4,
        # takes a fun (#2437)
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
        # takes a fun (#2437)
        filter: 2,
        # takes a fun (#2437)
        fold: 3,
        # takes a fun (#2437)
        map: 2,
        # takes a fun (#2437)
        merge: 3,
        # takes a fun (#2437)
        update: 3,
        # takes a fun (#2437)
        update: 4
      ]
    )
  end

  test ":proplists", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(:proplists, tmp_dir,
      skipped: [
        # every call reaches sets:new/0, which the client lacks
        get_keys: 1
      ]
    )
  end

  test ":sets", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(:sets, tmp_dir,
      skipped: [
        # takes a fun (#2437)
        filter: 2,
        # takes a fun (#2437)
        filtermap: 2,
        # takes a fun (#2437)
        fold: 3,
        # takes a fun (#2437)
        map: 2
      ]
    )
  end

  test ":maps", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(:maps, tmp_dir,
      skipped: [
        # takes a fun (#2437)
        filter: 2,
        # takes a fun (#2437)
        filtermap: 2,
        # takes a fun (#2437)
        fold: 3,
        # takes a fun (#2437)
        foreach: 2,
        # takes a fun (#2437)
        groups_from_list: 2,
        # takes a fun (#2437)
        groups_from_list: 3,
        # takes a fun (#2437)
        intersect_with: 3,
        # takes a fun (#2437)
        map: 2,
        # takes a fun (#2437)
        merge_with: 3,
        # takes a fun (#2437)
        update_with: 3,
        # takes a fun (#2437)
        update_with: 4
      ]
    )
  end

  test ":gb_trees", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(:gb_trees, tmp_dir,
      args: gb_trees_args(),
      skipped:
        [
          # takes a fun (#2437)
          map: 2
        ] ++
          otp_29_only(
            # every call reaches orddict:from_list/1, which the client lacks
            from_list: 1
          )
    )
  end

  test ":gb_sets", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(:gb_sets, tmp_dir,
      args: gb_sets_args(),
      skipped: [
        # takes a fun (#2437)
        filter: 2,
        # takes a fun (#2437)
        filtermap: 2,
        # takes a fun (#2437)
        fold: 3,
        # every call reaches ordsets:from_list/1, which the client lacks
        from_list: 1,
        # takes a fun (#2437)
        map: 2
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
        # takes a fun (#2437)
        delete_with: 2,
        # takes a fun (#2437)
        delete_with_r: 2,
        # takes a fun (#2437)
        filter: 2,
        # takes a fun (#2437)
        filtermap: 2,
        # takes a fun (#2437)
        fold: 3
      ]
    )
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
