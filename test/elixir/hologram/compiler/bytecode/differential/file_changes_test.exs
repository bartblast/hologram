defmodule Hologram.Compiler.Bytecode.Differential.FileChangesTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  # What the calls reach besides the test module.
  @otp_modules [
    ArgumentError,
    Enum,
    File,
    File.Error,
    Inspect,
    Inspect.Algebra,
    Inspect.BitString,
    Inspect.Integer,
    Inspect.Opts,
    IO,
    Kernel,
    Keyword,
    List,
    Path,
    String,
    String.Chars,
    String.Chars.Atom,
    String.Chars.BitString,
    String.Chars.Integer,
    String.Chars.List,
    UnicodeConversionError,
    :binary,
    :elixir_utils,
    :erl_posix_msg,
    :erlang,
    :file,
    :filelib,
    :filename,
    :lists,
    :os,
    :unicode
  ]

  # Makes the calls one after another, and gives their results and what the directory has afterwards. The
  # paths that File.rm_rf/1 gives are sorted, as the order of the names in a directory is up to the system.
  @source ~S"""
  -module(file_changes_test_calls).
  -export([run/2]).

  run(Dir, Calls) -> {[result(Call) || Call <- Calls], tree(Dir)}.

  result({Module, Function, Args}) ->
      try
          {ok, common(Function, apply(Module, Function, Args))}
      catch
          Class:Reason -> {error, Class, Reason}
      end.

  common(rm_rf, {ok, Paths}) -> {ok, lists:sort(Paths)};
  common('rm_rf!', Paths) -> lists:sort(Paths);
  common(_Function, Result) -> Result.

  tree(Dir) ->
      {ok, Names} = file:list_dir(Dir),
      [{Name, entry(unicode:characters_to_list([Dir, "/", Name]))} || Name <- lists:sort(Names)].

  entry(Path) ->
      case file:read_file(Path) of
          {ok, Content} -> Content;
          {error, eisdir} -> tree(Path)
      end.
  """

  # By the path in the directory of a case.
  @files %{
    "a.txt" => <<"abc", 0, 255>>,
    "dir/b.txt" => "b",
    "empty.txt" => ""
  }

  # Each mode or option that a pair is made of. Left out is what the client does in another way on purpose:
  # zstd, which it doesn't have, and a delayed_write with wrong values, which empties the file on the BEAM.
  @modes [
    :abc,
    :append,
    :binary,
    :compressed,
    :compressed_one,
    :delayed_write,
    :directory,
    :exclusive,
    :latin1,
    :list,
    :ram,
    :raw,
    :read,
    :read_ahead,
    :sync,
    :unicode,
    :write,
    1,
    {:delayed_write, 10, 10},
    {:encoding, :abc},
    {:encoding, {:utf16, :little}},
    {:error, :my_reason}
  ]

  # Paths in the directory of a case.
  @names [
    "a.txt",
    "empty.txt",
    "new.txt",
    "dir/b.txt",
    "dir/new.txt",
    "./dir//..///a.txt",
    "zażółć 😀.txt",
    "back\\slash",
    " ",
    "...",
    String.duplicate("a", 255),
    String.duplicate("a", 256),
    "dir",
    "dir/.",
    "dir/..",
    "missing/new.txt",
    "missing/../a.txt",
    "a.txt/new.txt",
    "a.txt/../new.txt",
    "a\0.txt"
  ]

  @moduletag :skip_on_windows
  @moduletag :tmp_dir

  # On the BEAM the tree of a directory is read with prim_file, which the file server of the VM calls for
  # the functions of file. There's only one file server, the tests that run at the same time keep it busy,
  # and some tests here have hundreds of cases. The calls of the cases themselves still go through it.
  setup_all do
    beam_source =
      @source
      |> String.replace("file:list_dir(", "prim_file:list_dir(")
      |> String.replace("file:read_file(", "prim_file:read_file(")

    [
      beam_binary: compile_erlang(beam_source),
      binary: compile_erlang(@source),
      opts: otp_module_opts(@otp_modules)
    ]
  end

  # Compares what the calls of each case give and change on the BEAM and on the client, and returns it:
  # the results of the calls, and the entries of the case's directory afterwards. A case is a function
  # that takes the path of its directory and gives a {module, function, args} tuple or a list of them.
  # Each case has a directory of its own, which is made again for each run, as the BEAM really changes
  # the files. The functions wait for the file system, so they run only as pausable code.
  #
  # The client follows Linux, and the tests run on macOS too, so a case can't be one where the two differ,
  # like writing to a path with a trailing slash, or to a name that isn't valid UTF-8.
  defp assert_changes_like_beam(cases, context) do
    %{beam_binary: beam_binary, binary: binary, opts: opts, tmp_dir: tmp_dir} = context

    root =
      tmp_dir
      |> Path.join("changes")
      |> Path.relative_to_cwd()

    calls =
      for {fun, index} <- Enum.with_index(cases) do
        dir = "#{root}/#{index}"
        case_calls = fun.(dir)

        {:run, [dir, List.wrap(case_calls)]}
      end

    archive = Path.join(tmp_dir, "changes.tar")
    pack_files!(archive, length(cases))
    unpack_files!(archive, root)

    expected =
      beam_binary
      |> run_beam(calls)
      |> Enum.map(&unzip/1)

    for pausable <- [:all, :listed] do
      unpack_files!(archive, root)
      opts = [pausable: pausable, setup_js: files_js(root)] ++ opts

      results =
        binary
        |> run_js(calls, tmp_dir, opts)
        |> Enum.map(&unzip/1)

      different =
        for {{:run, [_dir, call]}, beam, js} <- Enum.zip([calls, expected, results]),
            beam != js,
            do: {call, beam, js}

      assert different == []
    end

    # It fails when a run itself raised.
    Enum.map(expected, fn {:ok, result} -> result end)
  end

  # Packs the directories of the cases, each with the same files, for unpack_files!/2.
  defp pack_files!(archive, count) do
    entries =
      for index <- 0..(count - 1)//1, {name, content} <- @files do
        {~c"#{index}/#{name}", content}
      end

    :ok = :erl_tar.create(archive, entries)
  end

  # Makes the directories of the cases again. It runs system commands, since the functions of File send
  # each step to the one file server of the VM. The tests that run at the same time keep that one busy,
  # and with hundreds of cases the wait took most of a test's time.
  defp unpack_files!(archive, root) do
    for {command, args} <- [
          {"rm", ["-rf", root]},
          {"mkdir", ["-p", root]},
          {"tar", ["-xf", archive, "-C", root]}
        ] do
      assert {_output, 0} = System.cmd(command, args, stderr_to_stdout: true)
    end
  end

  # Two encoders can compress the same data to other bytes, so only the data is compared.
  defp unzip({:ok, {results, tree}}), do: {:ok, {results, unzip_entries(tree)}}

  defp unzip(error), do: error

  defp unzip_entries(tree) do
    for {name, entry} <- tree do
      case entry do
        <<0x1F, 0x8B, _rest::binary>> -> {name, {:gzip, :zlib.gunzip(entry)}}
        content when is_binary(content) -> {name, content}
        entries -> {name, unzip_entries(entries)}
      end
    end
  end

  # Each of the modes alone, and each pair of them.
  defp mode_lists do
    singles = Enum.map(@modes, &[&1])

    # The BEAM crashes on a list mode given twice.
    pairs =
      for first <- @modes,
          second <- @modes,
          {first, second} != {:list, :list},
          do: [first, second]

    singles ++ pairs
  end

  # The different reasons of the {error, Reason} results, sorted.
  defp error_reasons(results) do
    reasons = for {[{:ok, {:error, reason}}], _tree} <- results, uniq: true, do: reason

    Enum.sort(reasons)
  end

  # Gives the content of a file in the directory of a case, or nil when there's none.
  defp content({_results, tree}, name) do
    case List.keyfind(tree, name, 0) do
      {^name, content} -> content
      nil -> nil
    end
  end

  # Functions that take the directory of a case and give the path of each name in it, as a binary and as
  # a charlist.
  defp in_dir(names) do
    Enum.flat_map(names, fn name ->
      [&"#{&1}/#{name}", &String.to_charlist("#{&1}/#{name}")]
    end)
  end

  # Paths that aren't just a name in the directory, and terms that can't be a path.
  defp other_paths do
    [
      &[String.to_charlist(&1), [~c"/new", [?.]], :txt],
      fn _dir -> :"" end,
      fn _dir -> :"missing/new.txt" end
    ] ++ paths_without_atoms()
  end

  # Elixir's functions don't take an atom as a path or in one.
  defp paths_without_atoms do
    [
      &[&1, "/new.txt"],
      &[String.to_charlist(&1) | ~c"/new.txt"],
      &[String.to_charlist(&1), -1],
      &[String.to_charlist(&1), ~c"/", 0xD800],
      fn _dir -> "" end,
      fn _dir -> [] end,
      fn _dir -> 123 end,
      fn _dir -> {:a} end
    ]
  end

  # Paths for the functions that make or delete whole trees. The BEAM really does it, so each one stays in
  # the directory of its case: none leads to the directory itself or above it, and none is relative to the
  # working directory.
  defp tree_paths do
    names =
      (@names -- ["dir/.."]) ++
        ["dir/", "empty/", "empty/.", "new/", "new/a/b/", "new/./a//b", "missing/..", "a.txt/.."]

    in_dir(names) ++ paths_without_atoms()
  end

  # Cases that call each function with each path, in a directory that also has an empty one.
  defp path_cases(functions, paths) do
    for {module, function} <- functions, path <- paths do
      &[{:file, :make_dir, ["#{&1}/empty"]}, {module, function, [path.(&1)]}]
    end
  end

  # The reasons of the errors that the last calls of the cases return or raise, sorted.
  defp reasons(results) do
    results
    |> Enum.map(fn {call_results, _tree} -> reason(List.last(call_results)) end)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp reason({:ok, {:error, reason}}), do: reason
  defp reason({:ok, {:error, reason, _path}}), do: reason
  defp reason({:error, :error, %File.Error{reason: reason}}), do: reason
  defp reason(_result), do: nil

  # Cases that make the first step, the first two and so on, to compare what's there after each one.
  defp growing_cases(steps) do
    for count <- 1..length(steps) do
      fn dir ->
        steps
        |> Enum.take(count)
        |> Enum.map(& &1.(dir))
      end
    end
  end

  defp call(function, name), do: &{:file, function, ["#{&1}/#{name}"]}

  defp write(name, data), do: &{:file, :write_file, ["#{&1}/#{name}", data]}

  defp write(name, data, modes), do: &{:file, :write_file, ["#{&1}/#{name}", data, modes]}

  test "the data of file:write_file/2,3", context do
    valid = [
      "",
      "x",
      <<0, 128, 255>>,
      "żółć 😀",
      String.duplicate("0123456789", 10_000),
      [],
      ~c"xyz",
      [97, ["bc", [], [100]] | "e"]
    ]

    wrong = [
      :abc,
      1,
      1.5,
      [256],
      [-1],
      [:a],
      [97 | 98],
      <<5::size(3)>>,
      ["a", <<1::1>>],
      {:a},
      %{}
    ]

    cases =
      for data <- valid ++ wrong, name <- ["a.txt", "new.txt"] do
        [write(name, data), write(name, data, []), write(name, data, [:raw])]
      end

    results =
      cases
      |> List.flatten()
      |> assert_changes_like_beam(context)

    {valid_results, wrong_results} = Enum.split(results, length(valid) * 6)

    assert Enum.all?(valid_results, &match?({[{:ok, :ok}], _tree}, &1))
    assert Enum.all?(wrong_results, &match?({[{:ok, {:error, :badarg}}], _tree}, &1))
  end

  # The BEAM logs the crash of the process that compresses.
  @tag :capture_log
  test "the modes of file:write_file/3, alone and in pairs, for a file that exists", context do
    results =
      mode_lists()
      |> Enum.map(&write("a.txt", "xé", &1))
      |> assert_changes_like_beam(context)

    assert error_reasons(results) == [:badarg, :eexist, :einval, :function_clause, :my_reason]
    assert Enum.any?(results, &match?({[{:error, :error, :badarg}], _tree}, &1))
    assert Enum.any?(results, &(content(&1, ~c"a.txt") == <<"abc", 0, 255, "xé">>))
  end

  @tag :capture_log
  test "the modes of file:write_file/3, alone and in pairs, for a new file", context do
    results =
      mode_lists()
      |> Enum.map(&write("new.txt", "xé", &1))
      |> assert_changes_like_beam(context)

    assert error_reasons(results) == [:badarg, :einval, :function_clause, :my_reason]
    assert Enum.any?(results, &match?({[{:error, :error, :badarg}], _tree}, &1))
    assert Enum.any?(results, &(content(&1, ~c"new.txt") == {:gzip, "xé"}))
  end

  test "modes of file:write_file/3 that aren't a proper list", context do
    wrong = [:append, "append", {:append}, [:append | :abc], [:raw | :abc], [:abc | :raw]]
    cases = for modes <- wrong, data <- ["x", :abc], do: write("a.txt", data, modes)

    results = assert_changes_like_beam(cases, context)

    assert Enum.any?(results, &match?({[{:error, :error, :function_clause}], _tree}, &1))
    assert Enum.any?(results, &match?({[{:error, :error, :badarg}], _tree}, &1))
  end

  test "the encodings of file:write_file/3", context do
    data = for byte <- 0..255, into: "", do: <<byte>>

    encodings =
      for name <- [:latin1, :unicode, :utf8, :utf16, :utf32],
          encoding <- [name, {name, :big}, {name, :little}, {name, :abc}],
          do: {:encoding, encoding}

    wrong = [encoding: "utf8", encoding: 1, encoding: {:utf16, :big, 1}]

    cases =
      for mode <- [:latin1, :unicode, :utf8, :utf16] ++ encodings ++ wrong,
          modes <- [[mode], [mode, :append], [mode, :read], [mode, :raw], [mode, :compressed]],
          do: write("a.txt", data, modes)

    last_cases =
      for first <- encodings, last <- [:latin1, {:encoding, :utf16}, {:encoding, :abc}] do
        write("a.txt", data, [first, last])
      end

    results = assert_changes_like_beam(cases ++ last_cases, context)

    utf16 = :unicode.characters_to_binary(data, :latin1, :utf16)
    utf32 = :unicode.characters_to_binary(data, :latin1, {:utf32, :little})

    assert Enum.any?(results, &(content(&1, ~c"a.txt") == utf16))
    assert Enum.any?(results, &(content(&1, ~c"a.txt") == utf32))
    assert Enum.any?(results, &match?({[{:ok, {:error, :badarg}}], _tree}, &1))
  end

  test "the paths of file:write_file/2,3", context do
    modes = [[], [:append], [:exclusive], [:read], [:raw], [:raw, :exclusive], [:compressed]]
    args = [["x"]] ++ Enum.map(modes, &["x", &1]) ++ [[:abc], [:abc, []]]

    cases =
      for path <- in_dir(@names) ++ other_paths(), rest <- args do
        &{:file, :write_file, [path.(&1) | rest]}
      end

    results = assert_changes_like_beam(cases, context)
    reasons = for {[{:ok, {:error, reason}}], _tree} <- results, uniq: true, do: reason

    assert Enum.sort(reasons) == [:badarg, :eexist, :eisdir, :enametoolong, :enoent, :enotdir]
    assert Enum.any?(results, &(content(&1, ~c"zażółć 😀.txt") == "x"))
  end

  test "several calls of file:write_file/2,3 on the same file", context do
    steps = [
      write("new.txt", "abcdef"),
      write("new.txt", "xy", [:read]),
      write("new.txt", "gh", [:append]),
      write("new.txt", <<233>>, [:append, :unicode]),
      write("new.txt", "z", [:exclusive]),
      write("new.txt/a.txt", "z"),
      write("dir/../new.txt", "ij", [:append, :raw])
    ]

    result =
      steps
      |> growing_cases()
      |> assert_changes_like_beam(context)
      |> List.last()

    assert {call_results, _tree} = result

    assert Keyword.get_values(call_results, :ok) ==
             [:ok, :ok, :ok, :ok, {:error, :eexist}, {:error, :enotdir}, :ok]

    assert content(result, ~c"new.txt") == "xycdefghéij"
  end

  test "the paths of file:make_dir/1, file:delete/1,2 and file:del_dir/1", context do
    names =
      @names ++
        [
          ".",
          "..",
          "empty",
          "empty/",
          "empty/.",
          "empty/..",
          "new/",
          "dir/",
          "missing/.",
          "missing/..",
          "a.txt/.",
          "a.txt/.."
        ]

    # On macOS file:make_dir/1 gives another error for it than on Linux.
    file_with_slash = in_dir(["a.txt/"])

    functions = [
      {:make_dir, [], []},
      {:del_dir, [], file_with_slash},
      {:delete, [], file_with_slash},
      {:delete, [[]], file_with_slash},
      {:delete, [[:raw]], file_with_slash}
    ]

    cases =
      for {function, rest, more_paths} <- functions,
          path <- in_dir(names) ++ other_paths() ++ more_paths do
        &[{:file, :make_dir, ["#{&1}/empty"]}, {:file, function, [path.(&1) | rest]}]
      end

    results = assert_changes_like_beam(cases, context)

    reasons =
      for {[{:ok, :ok}, {:ok, {:error, reason}}], _tree} <- results, uniq: true, do: reason

    assert Enum.sort(reasons) ==
             [:badarg, :eexist, :einval, :enametoolong, :enoent, :enotdir, :eperm]

    assert Enum.any?(results, &(content(&1, ~c"zażółć 😀.txt") == []))
    assert Enum.any?(results, &(content(&1, ~c"a.txt") == nil))
    assert Enum.any?(results, &(content(&1, ~c"empty") == nil))
  end

  test "the options of file:delete/2", context do
    options = [:raw, :abc, 1, {:raw, true}, {:error, :my_reason}, {:error, :my_reason, 1}]
    lists = Enum.map(options, &[&1]) ++ for first <- options, last <- options, do: [first, last]
    improper_lists = for first <- options, last <- options, do: [first | last]

    paths = [&"#{&1}/a.txt", &"#{&1}/missing.txt", fn _dir -> "" end, fn _dir -> 1 end]

    cases =
      for path <- paths, opts <- [[]] ++ lists ++ improper_lists ++ options do
        &{:file, :delete, [path.(&1), opts]}
      end

    results = assert_changes_like_beam(cases, context)
    reasons = for {[{:ok, {:error, reason}}], _tree} <- results, uniq: true, do: reason

    assert Enum.sort(reasons) == [:badarg, :enoent, :my_reason]
    assert Enum.any?(results, &match?({[{:ok, :ok}], _tree}, &1))
    assert Enum.any?(results, &match?({[{:error, :error, :function_clause}], _tree}, &1))
  end

  test "several calls that make and delete in the same directory", context do
    steps = [
      call(:make_dir, "new"),
      call(:make_dir, "new"),
      call(:make_dir, "new/sub"),
      write("new/sub/a.txt", "x"),
      call(:del_dir, "new/sub"),
      call(:delete, "new/sub"),
      call(:delete, "new/sub/a.txt"),
      call(:delete, "new/sub/a.txt"),
      call(:del_dir, "new/sub"),
      call(:del_dir, "new/sub"),
      write("new/sub", "y"),
      call(:make_dir, "new/sub"),
      call(:del_dir, "new/sub"),
      call(:delete, "new/sub"),
      call(:make_dir, "new/sub/"),
      call(:del_dir, "new/../new/sub"),
      call(:del_dir, "new")
    ]

    {call_results, tree} =
      steps
      |> growing_cases()
      |> assert_changes_like_beam(context)
      |> List.last()

    assert Keyword.get_values(call_results, :ok) == [
             :ok,
             {:error, :eexist},
             :ok,
             :ok,
             {:error, :eexist},
             {:error, :eperm},
             :ok,
             {:error, :enoent},
             :ok,
             {:error, :enoent},
             :ok,
             {:error, :eexist},
             {:error, :enotdir},
             :ok,
             :ok,
             :ok,
             :ok
           ]

    refute List.keymember?(tree, ~c"new", 0)
  end

  test "the data and modes of File.write/2,3 and File.write!/2,3", context do
    data = ["", <<0, 255>>, "żółć", ~c"xyz", ["a", [98 | "c"]], [256], :abc, <<5::size(3)>>]

    modes = [
      [:append],
      [:charlist],
      [:charlist, :append],
      [:compressed],
      [:directory],
      [:exclusive],
      [:raw],
      [:read],
      [:read_ahead],
      [:utf8],
      [:utf8, :append],
      [encoding: :abc],
      [encoding: {:utf16, :little}],
      [:append | :abc],
      :append
    ]

    data_args = for content <- data, rest <- [[], [[]], [[:raw]]], do: [content | rest]
    mode_args = Enum.map(modes, &["xé", &1])

    cases =
      for function <- [:write, :write!],
          name <- ["a.txt", "new.txt"],
          args <- data_args ++ mode_args do
        &{File, function, ["#{&1}/#{name}" | args]}
      end

    results = assert_changes_like_beam(cases, context)

    assert reasons(results) == [:badarg, :eexist, :einval]
    assert Enum.any?(results, &(content(&1, ~c"new.txt") == {:gzip, "xé"}))
    assert Enum.any?(results, &(content(&1, ~c"new.txt") == "xÃ©"))
    assert Enum.any?(results, &match?({[{:error, :error, :function_clause}], _tree}, &1))
  end

  test "the paths of File.write/2 and File.write!/2", context do
    cases =
      for function <- [:write, :write!], path <- in_dir(@names) ++ paths_without_atoms() do
        &{File, function, [path.(&1), "x"]}
      end

    results = assert_changes_like_beam(cases, context)

    assert reasons(results) == [:badarg, :eisdir, :enametoolong, :enoent, :enotdir]
    assert Enum.any?(results, &(content(&1, ~c"zażółć 😀.txt") == "x"))
  end

  test "the paths of File.mkdir/1 and File.mkdir_p/1", context do
    functions = [{File, :mkdir}, {File, :mkdir!}, {File, :mkdir_p}, {File, :mkdir_p!}]

    results =
      functions
      |> path_cases(tree_paths())
      |> assert_changes_like_beam(context)

    assert reasons(results) == [:badarg, :eexist, :enametoolong, :enoent, :enotdir]
    assert Enum.any?(results, &(content(&1, ~c"missing") == [{~c"new.txt", []}]))
    assert Enum.any?(results, &(content(&1, ~c"new") == [{~c"a", [{~c"b", []}]}]))
  end

  test "the paths of File.rm/1 and File.rmdir/1", context do
    functions = [{File, :rm}, {File, :rm!}, {File, :rmdir}, {File, :rmdir!}]
    paths = tree_paths() ++ in_dir(["a.txt/"])

    results =
      functions
      |> path_cases(paths)
      |> assert_changes_like_beam(context)

    assert reasons(results) ==
             [:badarg, :eexist, :einval, :enametoolong, :enoent, :enotdir, :eperm]

    assert Enum.any?(results, &(content(&1, ~c"a.txt") == nil))
    assert Enum.any?(results, &(content(&1, ~c"empty") == nil))
  end

  test "the paths of File.rm_rf/1 and file:del_dir_r/1", context do
    functions = [{File, :rm_rf}, {File, :rm_rf!}, {:file, :del_dir_r}]
    paths = tree_paths() ++ in_dir(["a.txt/"])

    results =
      functions
      |> path_cases(paths)
      |> assert_changes_like_beam(context)

    assert reasons(results) == [:badarg, :einval, :enametoolong, :enoent, :enotdir]
    assert Enum.any?(results, &(content(&1, ~c"a.txt") == nil))
    assert Enum.any?(results, &(content(&1, ~c"dir") == nil))
  end

  test "the paths of filelib:ensure_dir/1 and filelib:ensure_path/1", context do
    # On macOS file:make_dir/1 gives another error for it than on Linux.
    dir_paths = tree_paths() ++ in_dir(["a.txt/"])

    cases =
      path_cases([filelib: :ensure_dir], dir_paths) ++
        path_cases([filelib: :ensure_path], tree_paths())

    results = assert_changes_like_beam(cases, context)

    assert reasons(results) == [:badarg, :eexist, :enametoolong, :enoent, :enotdir]
    assert Enum.any?(results, &(content(&1, ~c"missing") == []))
    assert Enum.any?(results, &(content(&1, ~c"missing") == [{~c"new.txt", []}]))
  end

  test "several calls of File's functions on the same tree", context do
    steps = [
      &{File, :mkdir_p, ["#{&1}/new/żółć 😀/c"]},
      &{File, :mkdir_p!, ["#{&1}/new/żółć 😀/c"]},
      &{File, :write, ["#{&1}/new/żółć 😀/c/back\\slash", "x"]},
      &{File, :write!, ["#{&1}/new/żółć 😀/c/back\\slash", "y", [:append]]},
      &{:filelib, :ensure_dir, ["#{&1}/new/d/e/f.txt"]},
      &{:filelib, :ensure_path, ["#{&1}/new/d/e/f.txt"]},
      &{File, :write, ["#{&1}/new/d/e/f.txt", "x"]},
      &{File, :rmdir, ["#{&1}/new"]},
      &{File, :rm_rf, ["#{&1}/new/d/e"]},
      &{File, :rmdir!, ["#{&1}/new/d"]},
      &{File, :write, ["#{&1}/new/a.txt", "x"]},
      &{File, :rm!, ["#{&1}/new/a.txt"]},
      &{File, :rm_rf!, ["#{&1}/new"]},
      &{File, :rm_rf, ["#{&1}/new"]},
      &{File, :mkdir_p, ["#{&1}/new/a/b"]},
      &{:file, :del_dir_r, ["#{&1}/new"]},
      &{:file, :del_dir_r, ["#{&1}/new"]}
    ]

    {call_results, tree} =
      steps
      |> growing_cases()
      |> assert_changes_like_beam(context)
      |> List.last()

    assert [
             :ok,
             :ok,
             :ok,
             :ok,
             :ok,
             :ok,
             {:error, :eisdir},
             {:error, :eexist},
             {:ok, [_dir, _file]},
             :ok,
             :ok,
             :ok,
             [_new, _new_dir, _new_sub_dir, _new_file],
             {:ok, []},
             :ok,
             :ok,
             {:error, :enoent}
           ] = Keyword.get_values(call_results, :ok)

    refute List.keymember?(tree, ~c"new", 0)
  end
end
