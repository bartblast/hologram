defmodule Hologram.Compiler.Bytecode.DifferentialTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  require Hologram.NativeRecord

  alias Hologram.NativeRecord
  alias Hologram.Test.BytecodeRunner
  alias Hologram.Test.MadeFun

  @moduletag :tmp_dir

  # Each module's :skipped list names the exported functions the run may skip, one per line and
  # sorted, so that a PR making a function compile removes its line. A function is skipped too when
  # no call passes, like one whose every call reaches a function the client lacks, or when the only
  # passing calls raise while others reach such a function. C functions are always skipped and never
  # listed. Each comment names everything the function waits on.

  test ":lists", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(:lists, tmp_dir, args: lists_args())
  end

  test ":ordsets", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(:ordsets, tmp_dir,
      skipped: [
        # every call reaches lists:filtermap/2, which the client lacks
        filtermap: 2,
        # every call reaches lists:usort/1, which the client lacks
        from_list: 1,
        # every call that doesn't raise reaches lists:usort/1, which the client lacks
        map: 2,
        # every call reaches lists:umerge/1, which the client lacks
        union: 1
      ]
    )
  end

  test ":orddict", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(:orddict, tmp_dir, args: orddict_args())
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
      args: sets_args(),
      skipped: [
        # every call that doesn't raise reaches a function the client lacks: lists:filtermap/2 for a
        # version 2 set, proplists:get_value/3 for a version 1 set
        filtermap: 2,
        # every call that doesn't raise reaches a function the client lacks:
        # erts_internal:mc_iterator/1 for a version 2 set, proplists:get_value/3 for a version 1 set
        map: 2
      ]
    )
  end

  test ":maps", %{tmp_dir: tmp_dir} do
    run =
      assert_module_runs_like_beam(:maps, tmp_dir,
        args: maps_args(),
        # sorts with the client's hand-written lists:sort/2, which compares other pairs than the
        # BEAM, so a fun that isn't a real order, or that raises, gives another result
        known: %{{:iterator, 2} => "#2287"}
      )

    # Only the calls with a fun are known to differ, not the ones with an order atom.
    assert Enum.all?(run.known, fn {{:iterator, [_map, order]}, _beam, _js} ->
             is_function(order)
           end)
  end

  test ":gb_trees", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(:gb_trees, tmp_dir,
      args: gb_trees_args(),
      skipped:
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
        # every call that doesn't raise reaches ordsets:from_list/1, which the client lacks
        filtermap: 2,
        # every call reaches ordsets:from_list/1, which the client lacks
        from_list: 1,
        # every call that doesn't raise reaches ordsets:from_list/1, which the client lacks
        map: 2
      ]
    )
  end

  test ":queue", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(:queue, tmp_dir,
      skipped: [
        # every call that doesn't raise reaches lists:filtermap/2, which the client lacks
        filtermap: 2
      ]
    )
  end

  test ":unicode_util", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(:unicode_util, tmp_dir)
  end

  test ":unicode", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(:unicode, tmp_dir, other_modules: [:unicode_util])
  end

  test ":string", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(:string, tmp_dir,
      other_modules: [:lists, :unicode, :unicode_util]
    )
  end

  test ":os", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(:os, tmp_dir,
      known: %{
        # reads the environment of the BEAM's OS process
        {:getenv, 0} => "by design",
        # reads the BEAM's clock, which starts from another origin
        {:perf_counter, 1} => "by design",
        # reads the OS the BEAM runs on
        {:type, 0} => "by design",
        # reads the version of the OS the BEAM runs on
        {:version, 0} => "by design"
      },
      skipped: [
        # calls os:do_cmd/2, which can't compile, since it receives messages from a port
        cmd: 1,
        # calls os:do_cmd/2, which can't compile, since it receives messages from a port
        cmd: 2,
        # every call reaches filename:pathtype/1, which this test's runtime doesn't load, and then
        # file:read_file_info/1, which the client lacks (#1532)
        find_executable: 1,
        # every call reaches filename:pathtype/1, which this test's runtime doesn't load, and then
        # file:read_file_info/1, which the client lacks (#1532)
        find_executable: 2,
        # the only call reaches application:get_env/2, which the client lacks, and then
        # file:read_file_info/2, which the client lacks too (#1532)
        internal_init_cmd_shell: 0
      ]
    )
  end

  # filename picks its path rules by os:type/0, which is win32 on a Windows BEAM and {:unix, :web} on
  # the client.
  @tag :skip_on_windows
  test ":filename", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(:filename, tmp_dir,
      args: filename_args(),
      known: %{
        # reads the home folder, the environment and the OS of the machine the BEAM runs on
        {:basedir, 2} => "by design",
        # reads the home folder, the environment and the OS of the machine the BEAM runs on
        {:basedir, 3} => "by design"
      },
      other_modules: [:lists, :os, :string, :unicode, :unicode_util],
      skipped: [
        # every call that doesn't raise reaches file:get_cwd/0, which the client lacks (#1532)
        absname: 1
      ]
    )
  end

  # filename picks its path rules by os:type/0, which is win32 on a Windows BEAM and {:unix, :web} on
  # the client.
  @tag :skip_on_windows
  test ":filelib", %{tmp_dir: tmp_dir} do
    # The run calls each function on the BEAM too, even a skipped one, and these create the directories
    # they're given.
    writing = [ensure_dir: 1, ensure_path: 1]
    only = :filelib.module_info(:exports) -- ([module_info: 0, module_info: 1] ++ writing)

    assert_module_runs_like_beam(:filelib, tmp_dir,
      only: only,
      args: filelib_args(),
      other_modules: [:filename, :lists, :os, :sets, :unicode, :unicode_util],
      skipped: [
        # every call reaches file:read_file_info/1, which the client lacks (#1532)
        file_size: 1,
        # every call reaches application:get_env/2, which the client lacks, and then
        # file:read_file_info/1, which the client lacks too (#1532)
        find_file: 2,
        # every call that doesn't raise reaches application:get_env/2, which the client lacks, and then
        # file:read_file_info/1, which the client lacks too (#1532)
        find_source: 1,
        # every call reaches application:get_env/2, which the client lacks, and then
        # file:read_file_info/1, which the client lacks too (#1532)
        find_source: 2,
        # every call that doesn't raise reaches file:list_dir/1 and then file:read_file_info/1, which
        # the client lacks (#1532)
        fold_files: 5,
        # every call reaches file:read_file_info/1, which the client lacks (#1532)
        is_dir: 1,
        # every call reaches file:read_file_info/1, which the client lacks (#1532)
        is_file: 1,
        # every call reaches file:read_file_info/1, which the client lacks (#1532)
        is_regular: 1,
        # every call reaches file:read_file_info/1, which the client lacks (#1532)
        last_modified: 1,
        # every call that doesn't raise reaches file:list_dir/1, file:read_file_info/1 or
        # file:read_link_info/1, which the client lacks (#1532)
        wildcard: 1,
        # every call that doesn't raise reaches file:list_dir/1, file:read_file_info/1 or
        # file:read_link_info/1, which the client lacks (#1532)
        wildcard: 2
      ]
    )
  end

  # Character data nested deeper than JS recursion goes, which the BEAM reads. The module builds the
  # data itself, since node can't parse a literal this deep, and walks the result with the same
  # function, since a result this deep can't come back from node.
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
      timeout: 300_000
    )
  end

  test ":elixir_aliases", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(:elixir_aliases, tmp_dir,
      args: elixir_aliases_args(),
      skipped: [
        # every call that doesn't raise reaches erlang:get/1, which the client lacks
        ensure_loaded: 3,
        # every call that doesn't raise reaches elixir_config:is_bootstrap/0, which this test's
        # runtime doesn't load, since it loads only the module under test
        inspect: 1
      ]
    )
  end

  # Its other exports write to the running compiler's config server.
  test ":elixir_config", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(:elixir_config, tmp_dir, only: [identifier_tokenizer: 0])
  end

  # Elixir 1.20 dropped jaro_similarity/2.
  if Version.match?(System.version(), "< 1.20.0") do
    test ":elixir_utils", %{tmp_dir: tmp_dir} do
      assert_module_runs_like_beam(:elixir_utils, tmp_dir,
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
        other_modules: [:unicode_util]
      )
    end
  end

  # Generated args are never a list of atoms and binaries, so no generated call returns a value.
  # The client's binary_to_existing_atom/2 makes a missing atom instead of raising, so no part list
  # here makes a new one.
  defp elixir_aliases_args do
    parts = [[Foo, "Bar"], [nil, Foo], ["Elixir.Foo", :bar], [], [String, "Tokenizer"]]

    args_of([concat: 1, safe_concat: 1], Enum.map(parts, &[&1]))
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

  # Drawn tuples rarely all have the key position, and drawn lists are rarely of equal length, which
  # zipwith/3 and zipwith3/4 need to return a value.
  defp lists_args do
    tuple_lists = [[{1, :a}], [{1, :a}, {2, :b}, {3, :c}], [{:a, 1, 2}, {:b, 3}]]
    equal_lists = [{[1], [:a], [2.5]}, {[1, 2, 3], [:a, :b, :c], ["x", "y", "z"]}]

    %{
      {:concat, 1} => Enum.map(floats(), &[[&1]]),
      {:keymap, 3} =>
        for(
          fun <- made_funs(1),
          position <- [1, 2],
          tuples <- tuple_lists,
          do: [fun, position, tuples]
        ),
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
  # more than the 16 buckets a set starts with. Skipped functions keep their args for when they
  # compile.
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
  # two hashes rarely pick the same one. Deleting an element a set holds reaches lists:delete/2, which
  # the client lacks, so those calls are skipped until it's ported.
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

    %{
      {:intersect_with, 3} => with_maps,
      # The first always differs, since the BEAM compares 1 and 2 first and the client 2 and 3, so the
      # :known entry doesn't depend on the seed. The second has one pair to compare, so it raises
      # alike.
      {:iterator, 2} =>
        for(
          map <- [map, %{1 => :a, 2 => :b}],
          do: [map, MadeFun.build(2, {{:raise, :error}})]
        ),
      {:merge_with, 3} => with_maps,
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

  defp args_of(functions, args), do: Map.new(functions, &{&1, args})

  # Skip list entries for functions OTP 28 doesn't have, like gb_trees:from_list/1.
  defp otp_29_only(entries) do
    if String.to_integer(System.otp_release()) >= 29, do: entries, else: []
  end
end
