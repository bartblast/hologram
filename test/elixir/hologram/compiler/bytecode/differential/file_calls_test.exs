defmodule Hologram.Compiler.Bytecode.Differential.FileCallsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  alias Hologram.Test.FilesFixture

  # What the calls reach besides the test module.
  @otp_modules [
    Enum,
    File,
    File.Error,
    File.Stat,
    IO,
    Kernel,
    Keyword,
    List,
    Path,
    :elixir_utils,
    :erl_posix_msg,
    :file,
    :filelib,
    :filename,
    :lists,
    :os,
    :re,
    :unicode
  ]

  # Gives what both sides have in common of a result that can't be the same. A file's info has the times,
  # the owner and the like of the system, and a directory has a size of its own there. The order of the
  # names in a directory is up to the system too.
  @source ~S"""
  -module(file_calls_test_calls).
  -export([cwd/3, elixir_cwd/3, fold/2, info/3, ls/1, names/2, other_cwd/2, stat/3, struct_stat/3]).
  -export([wrong_cwd/2]).

  info(Function, Path, Opts) -> common(file:Function(Path, Opts)).

  common({ok, Info}) -> {ok, element(1, Info), common(element(3, Info), element(2, Info))};
  common(Error) -> Error.

  common(directory, _Size) -> directory;
  common(Type, Size) -> {Type, Size}.

  stat(Function, Path, Opts) -> struct_common('Elixir.File':Function(Path, Opts)).

  struct_stat(Function, Path, Opts) -> struct_common({ok, 'Elixir.File':Function(Path, Opts)}).

  struct_common({ok, #{'__struct__' := Struct, size := Size, type := Type}}) ->
      {ok, Struct, common(Type, Size)};
  struct_common(Error) -> Error.

  names(Function, Path) -> sorted(file:Function(Path)).

  ls(Path) -> sorted('Elixir.File':ls(Path)).

  sorted({ok, Names}) -> {ok, lists:sort(Names)};
  sorted(Error) -> Error.

  fold(Path, Pattern) ->
      lists:sort(filelib:fold_files(Path, Pattern, true, fun(File, Acc) -> [File | Acc] end, [])).

  cwd(Dir, File, Missing) ->
      Old = file:get_cwd(),
      Set = file:set_cwd(Dir),
      Same = file:get_cwd() =:= Old,
      {Set, Same, file:read_file(File), file:read_file(Missing), filelib:is_dir(".")}.

  elixir_cwd(Dir, File, Missing) ->
      Old = 'Elixir.File':cwd(),
      Set = 'Elixir.File':cd(Dir),
      Same = 'Elixir.File':cwd() =:= Old,
      In = 'Elixir.File':'cd!'(Dir, fun() -> 'Elixir.File':read(File) end),
      {Set, Same, In, 'Elixir.File':'exists?'(Missing)}.

  other_cwd(Dir, File) ->
      In = 'Elixir.File':'cd!'(Dir, fun() -> {'Elixir.File':'cwd!'(), 'Elixir.File':read(File)} end),
      Back = 'Elixir.File':'cwd!'(),
      Set = file:set_cwd(Dir),
      {In, Back, Set, file:get_cwd(), file:read_file(File)}.

  wrong_cwd(erlang, Dir) -> file:set_cwd(Dir);
  wrong_cwd(elixir, Dir) -> 'Elixir.File':cd(Dir);
  wrong_cwd(elixir_raise, Dir) -> 'Elixir.File':'cd!'(Dir).
  """

  @moduletag :skip_on_windows
  @moduletag :tmp_dir

  setup_all do
    [binary: compile_erlang(@source), opts: otp_module_opts(@otp_modules)]
  end

  setup %{tmp_dir: tmp_dir} do
    dir = FilesFixture.create!(tmp_dir)

    [
      dir: dir,
      paths:
        FilesFixture.file_paths(dir) ++
          FilesFixture.directory_paths(dir) ++ FilesFixture.wrong_paths(dir)
    ]
  end

  # Compares the results of the BEAM and of the client, which has the same files, and returns them. The
  # functions wait for the file system, so they run only as pausable code.
  defp assert_reads_like_beam(calls, context) do
    %{binary: binary, dir: dir, opts: opts, tmp_dir: tmp_dir} = context
    expected = run_beam(binary, calls)

    for pausable <- [:all, :listed] do
      opts = [pausable: pausable, setup_js: files_js(dir)] ++ opts

      results = run_js(binary, calls, tmp_dir, opts)

      different =
        for {call, beam, js} <- Enum.zip([calls, expected, results]),
            beam != js,
            do: {call, beam, js}

      assert different == []
    end

    expected
  end

  test "the size and the type of a file's info with :file", %{paths: paths} = context do
    calls =
      for function <- [:read_file_info, :read_link_info],
          path <- paths,
          opts <- [[], [:raw], [time: :posix], [:raw, time: :universal], [:other], :raw],
          do: {:info, [function, path, opts]}

    results = assert_reads_like_beam(calls, context)

    assert {:ok, {:ok, :file_info, {:regular, 14}}} in results
    assert {:ok, {:ok, :file_info, :directory}} in results
    assert {:ok, {:error, :enotdir}} in results
  end

  test "the size and the type of a file's info with File", %{paths: paths} = context do
    calls =
      for {name, functions} <- [stat: [:stat, :lstat], struct_stat: [:stat!, :lstat!]],
          function <- functions,
          path <- paths,
          opts <- [[], [time: :posix]],
          do: {name, [function, path, opts]}

    results = assert_reads_like_beam(calls, context)

    assert {:ok, {:ok, File.Stat, {:regular, 14}}} in results
    assert {:ok, {:ok, File.Stat, :directory}} in results
    assert Enum.any?(results, &match?({:error, :error, %File.Error{reason: :enotdir}}, &1))
  end

  test "the names in a directory with several entries", %{dir: dir} = context do
    path = "#{dir}/many"

    calls = [{:names, [:list_dir, path]}, {:names, [:list_dir_all, path]}, {:ls, [path]}]

    assert [{:ok, {:ok, names}}, {:ok, {:ok, names}}, {:ok, {:ok, binary_names}}] =
             assert_reads_like_beam(calls, context)

    assert length(names) == 6
    assert length(binary_names) == 6
  end

  test "filelib:fold_files/5 with several files", %{dir: dir} = context do
    path = String.to_charlist(dir)
    calls = for pattern <- [~c".*", ~c"\\.txt$", ~c"^a"], do: {:fold, [path, pattern]}

    assert [{:ok, all}, {:ok, texts}, {:ok, [_many, _one]}] =
             assert_reads_like_beam(calls, context)

    assert length(all) == 7
    assert length(texts) == 5
  end

  # Other tests run in the working directory at the same time, so it's changed to the one it already
  # is. The two sides have another one, so only whether it stays the same is compared.
  test "the working directory", %{dir: dir} = context do
    file = "#{dir}/one/a.txt"
    [top_dir | _rest] = Path.split(dir)

    calls =
      for name <- [:cwd, :elixir_cwd],
          path <- [".", "#{top_dir}/.."],
          do: {name, [path, file, "missing.txt"]}

    text = "line 1\nline 2\n"
    erlang_result = {:ok, {:ok, true, {:ok, text}, {:error, :enoent}, true}}
    elixir_result = {:ok, {:ok, true, {:ok, text}, false}}

    assert assert_reads_like_beam(calls, context) ==
             [erlang_result, erlang_result, elixir_result, elixir_result]
  end

  # Only on the client, as the BEAM would really change the directory the other tests run in.
  test "changing the working directory", %{dir: dir} = context do
    %{binary: binary, opts: opts, tmp_dir: tmp_dir} = context
    start_dir = "/$hologram/files"
    new_dir = "#{start_dir}/#{dir}/one"
    text = "line 1\nline 2\n"

    for pausable <- [:all, :listed] do
      opts = [pausable: pausable, setup_js: files_js(dir)] ++ opts

      assert run_js(binary, [{:other_cwd, ["#{dir}/one", "a.txt"]}], tmp_dir, opts) == [
               {:ok,
                {{new_dir, {:ok, text}}, start_dir, :ok, {:ok, String.to_charlist(new_dir)},
                 {:ok, text}}}
             ]
    end
  end

  test "a working directory that can't be set", %{dir: dir} = context do
    # The BEAM would really change to a path that leads to a directory.
    paths = ["#{dir}/missing", "#{dir}/one/a.txt", "#{dir}/one/a.txt/b", "one\0", "", 123, {:a}]

    calls =
      for language <- [:erlang, :elixir, :elixir_raise],
          path <- paths,
          do: {:wrong_cwd, [language, path]}

    results = assert_reads_like_beam(calls, context)

    refute {:ok, :ok} in results
    assert {:ok, {:error, :enotdir}} in results
  end
end
