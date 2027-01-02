defmodule Hologram.Compiler.Bytecode.Differential.OpenFilesTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  alias Hologram.Test.FilesFixture

  # What the calls reach besides the test module.
  @otp_modules [
    :erl_posix_msg,
    :erlang,
    :file,
    :lists,
    :prim_buffer,
    :prim_file,
    :proplists,
    :raw_file_io,
    :raw_file_io_list,
    :unicode
  ]

  # Opens a file, makes the calls on it one after another, and gives their results. An open file has a
  # reference of its own on both sides, so only the modules that read it are given. The client leaves out the
  # one that delays writes, so the BEAM's is given as the one under it.
  @source ~S"""
  -module(open_files_test_calls).
  -export([run/4]).

  run(Module, Path, Modes, Calls) ->
      case result(Module, open, [Path, Modes]) of
          {ok, {ok, File}} -> {opened(File), [call(File, Call) || Call <- Calls]};
          Result -> Result
      end.

  opened({file_descriptor, raw_file_io_list, File}) -> [raw_file_io_list | opened(File)];
  opened({file_descriptor, raw_file_io_delayed, _}) -> [prim_file];
  opened({file_descriptor, Module, #{handle := Handle}}) when is_reference(Handle) -> [Module].

  call(File, {copy_to_itself, Args}) -> result(file, copy, [File, File | Args]);
  call(File, {Module, Function, Args}) -> result(Module, Function, [File | Args]);
  call(File, {other_process, Call}) ->
      Pid = self(),
      Ref = make_ref(),
      spawn(fun() -> Pid ! {Ref, call(File, Call)} end),
      receive {Ref, Result} -> Result end.

  result(Module, Function, Args) ->
      try
          {ok, apply(Module, Function, Args)}
      catch
          Class:Reason -> {error, Class, Reason}
      end.
  """

  @plain_modes [
    [:raw],
    [:raw, :read],
    [:raw, :binary],
    [:raw, :binary, :read_ahead],
    [:raw, :binary, {:read_ahead, 3}],
    [:raw, {:read_ahead, 3}]
  ]

  @delayed_write_modes [
    [:raw, :binary, :delayed_write],
    [:raw, :delayed_write, :read_ahead],
    [:raw, :binary, {:delayed_write, 10, 10}]
  ]

  # The ways of opening a file to read it in parts.
  @modes @plain_modes ++ @delayed_write_modes

  @moduletag :skip_on_windows
  @moduletag :tmp_dir

  setup_all do
    opts = otp_module_opts(@otp_modules)
    ported = opts[:ported] ++ c_functions(:prim_file)

    [binary: compile_erlang(@source), opts: Keyword.put(opts, :ported, ported)]
  end

  setup %{tmp_dir: tmp_dir} do
    dir = FilesFixture.create!(tmp_dir)
    [dir: dir, path: "#{dir}/one/a.txt"]
  end

  defp assert_runs_like_beam(calls, context) do
    assert_file_calls_run_like_beam(
      context.binary,
      calls,
      context.dir,
      context.tmp_dir,
      context.opts
    )
  end

  # The results of the file's calls, one list for each way of opening it.
  defp run_in_each_mode(path, calls, context, modes \\ @modes) do
    modes
    |> Enum.map(&{:run, [:file, path, &1, calls]})
    |> assert_runs_like_beam(context)
    |> Enum.map(fn {:ok, {_modules, results}} -> results end)
  end

  for module <- [:file, :prim_file, :raw_file_io] do
    @module module
    # prim_file takes no mode that raw_file_io handles.
    @module_modes if module == :prim_file,
                    do: [[], [:read], [:raw, :binary]],
                    else: @modes

    test "#{inspect(module)}.open/2 and close/1", %{dir: dir, path: path} = context do
      paths = [
        path,
        "#{dir}/many/empty.txt",
        "#{dir}/many/zażółć 😀.txt",
        "#{dir}/one",
        "#{dir}/missing",
        "#{dir}/one/a.txt/b"
      ]

      calls =
        for path <- paths,
            modes <- @module_modes,
            do: {:run, [@module, path, modes, [{:file, :close, []}, {:file, :close, []}]]}

      results = assert_runs_like_beam(calls, context)

      assert {:ok, {[:prim_file], [ok: :ok, ok: {:error, :einval}]}} in results
      assert {:ok, {:ok, {:error, :eisdir}}} in results
      assert {:ok, {:ok, {:error, :enoent}}} in results
      assert {:ok, {:ok, {:error, :enotdir}}} in results
    end
  end

  test "the modules that read a file, by its modes", %{path: path} = context do
    calls = for modes <- @modes, do: {:run, [:file, path, modes, []]}

    assert assert_runs_like_beam(calls, context) ==
             for(
               modes <- @modes,
               do:
                 {:ok,
                  {if(:binary in modes, do: [:prim_file], else: [:raw_file_io_list, :prim_file]),
                   []}}
             )
  end

  test "paths and modes that a file can't be opened with", %{dir: dir, path: path} = context do
    wrong_modes = [
      [:raw, :abc],
      [:raw, :ram],
      [:raw, {:read_ahead, -1}],
      [:raw, {:read_ahead, :abc}],
      [:raw, 1],
      [:raw | :read],
      [:raw, {:error, :my_reason}],
      :raw
    ]

    calls =
      for(modes <- wrong_modes, do: {:run, [:file, path, modes, []]}) ++
        for path <- FilesFixture.wrong_paths(dir), do: {:run, [:file, path, [:raw, :binary], []]}

    results = assert_runs_like_beam(calls, context)

    assert {:ok, {:ok, {:error, :badarg}}} in results
  end

  test "reading by bytes", %{path: path} = context do
    calls = for size <- [0, 1, 4, 7, 100, 1], do: {:file, :read, [size]}

    for results <- run_in_each_mode(path, calls, context) do
      assert [_none, {:ok, {:ok, _one}}, _four, {:ok, {:ok, _seven}}, {:ok, {:ok, _rest}}, last] =
               results

      assert last == {:ok, :eof}
    end
  end

  test "reading by lines", %{dir: dir, path: path} = context do
    calls = List.duplicate({:file, :read_line, []}, 4)
    eof = {:ok, :eof}

    for results <- run_in_each_mode(path, calls, context) do
      assert [{:ok, {:ok, _line1}}, {:ok, {:ok, _line2}}, ^eof, ^eof] = results
    end

    # Ends with \r\n and a line without an end, and has chars of several bytes.
    for results <- run_in_each_mode("#{dir}/many/sub/c.txt", calls, context) do
      assert [{:ok, {:ok, _line1}}, {:ok, {:ok, _line2}}, ^eof, ^eof] = results
    end
  end

  test "reading by bytes and by lines in turns, with moves in between", %{path: path} = context do
    calls = [
      {:file, :read, [2]},
      {:file, :read_line, []},
      {:file, :position, [{:cur, 0}]},
      {:file, :position, [{:cur, -3}]},
      {:file, :read, [5]},
      {:file, :position, [1]},
      {:file, :read_line, []},
      {:file, :position, [{:eof, -2}]},
      {:file, :read, [10]},
      {:file, :position, [:bof]},
      {:file, :read, [1]},
      {:file, :position, [:cur]},
      {:file, :position, [:eof]},
      {:file, :read_line, []},
      {:file, :position, [{:bof, 100}]},
      {:file, :read, [1]}
    ]

    for results <- run_in_each_mode(path, calls, context) do
      assert {:ok, {:ok, 7}} = Enum.at(results, 2)
      assert {:ok, {:ok, 4}} = Enum.at(results, 3)
      assert {:ok, {:ok, 14}} = Enum.at(results, 12)
      assert {:ok, :eof} = List.last(results)
    end
  end

  test "moves that can't be made", %{path: path} = context do
    calls =
      for location <- [
            -1,
            {:bof, -1},
            {:cur, -1},
            {:eof, -15},
            :abc,
            {:abc, 1},
            {:bof, :abc},
            "a"
          ],
          do: {:file, :position, [location]}

    for results <- run_in_each_mode(path, calls, context) do
      assert Enum.all?(results, &match?({:ok, {:error, _reason}}, &1))
      assert {:ok, {:error, :einval}} in results
      assert {:ok, {:error, :badarg}} in results
    end
  end

  test "reading at a position", %{path: path} = context do
    calls = [
      {:file, :pread, [0, 4]},
      {:file, :pread, [5, 100]},
      {:file, :pread, [14, 1]},
      {:file, :pread, [0, 0]},
      {:file, :pread, [[{0, 1}, {13, 2}, {20, 1}, {7, 4}]]},
      {:file, :pread, [[]]},
      {:file, :pread, [-1, 1]},
      {:file, :pread, [0, -1]},
      {:file, :pread, [:abc, 1]},
      {:file, :pread, [:abc]},
      {:file, :read, [3]}
    ]

    for results <- run_in_each_mode(path, calls, context) do
      assert {:ok, {:ok, [_part1, _part2, :eof, _part3]}} = Enum.at(results, 4)
      assert {:ok, {:ok, _start}} = List.last(results)
    end
  end

  # With delayed_write the error ends the BEAM's process that delays the writes.
  test "reading at the positions of an improper list", %{path: path} = context do
    calls = [{:file, :pread, [[{0, 1} | :abc]]}, {:file, :read, [3]}]

    for results <- run_in_each_mode(path, calls, context, @plain_modes) do
      assert [{:error, :error, :function_clause}, {:ok, {:ok, _start}}] = results
    end
  end

  test "advice and syncs", %{path: path} = context do
    advices = [:normal, :sequential, :random, :no_reuse, :will_need, :dont_need]

    calls =
      for(advice <- advices, do: {:file, :advise, [0, 10, advice]}) ++
        [
          {:file, :advise, [0, 10, :abc]},
          {:file, :advise, [:abc, 10, :normal]},
          {:file, :datasync, []},
          {:file, :sync, []}
        ]

    for results <- run_in_each_mode(path, calls, context) do
      assert List.starts_with?(results, List.duplicate({:ok, :ok}, 6))
    end
  end

  # With delayed_write the BEAM gives the error of a write only to a later call (#3352).
  test "writing to a file opened for reading", %{path: path} = context do
    calls = [
      {:file, :write, ["abc"]},
      {:file, :write, [[~c"a", "b"]]},
      {:file, :write, [:abc]},
      {:file, :pwrite, [0, "abc"]},
      {:file, :pwrite, [[{0, "a"}, {1, "b"}]]},
      {:file, :read, [2]}
    ]

    for results <- run_in_each_mode(path, calls, context, @plain_modes) do
      assert hd(results) == {:ok, {:error, :ebadf}}
    end
  end

  # raw_file_io_list has no copy/3, so a file opened without :binary can't be copied to another one.
  test "copying to a file opened for reading", %{path: path} = context do
    calls = [{:copy_to_itself, [0]}, {:copy_to_itself, [3]}, {:copy_to_itself, []}]

    for results <- run_in_each_mode(path, calls, context, [[:raw, :binary]]) do
      assert results == [{:ok, {:ok, 0}}, {:ok, {:error, :ebadf}}, {:ok, {:error, :ebadf}}]
    end

    for results <- run_in_each_mode(path, calls, context, [[:raw]]) do
      assert Enum.all?(results, &match?({:error, :error, :undef}, &1))
    end
  end

  # With delayed_write the BEAM takes the data of a write also once the file is closed (#3352).
  test "every call on a closed file", %{path: path} = context do
    calls = [
      {:file, :close, []},
      {:file, :read, [1]},
      {:file, :read_line, []},
      {:file, :pread, [0, 1]},
      {:file, :pread, [[{0, 1}]]},
      {:file, :position, [0]},
      {:file, :advise, [0, 1, :normal]},
      {:file, :datasync, []},
      {:file, :sync, []},
      {:file, :write, ["a"]},
      {:file, :pwrite, [0, "a"]},
      {:file, :truncate, []}
    ]

    for results <- run_in_each_mode(path, calls, context, @plain_modes) do
      assert [{:ok, :ok} | others] = results
      assert Enum.uniq(others) == [{:ok, {:error, :einval}}]
    end
  end

  test "calls with wrong args", %{path: path} = context do
    calls = [
      {:file, :read, [-1]},
      {:file, :read, [:abc]},
      {:file, :pread, ["a", "b"]},
      {:file, :pread, [[{0, :abc}]]},
      {:file, :read, [1]}
    ]

    for results <- run_in_each_mode(path, calls, context) do
      assert {:ok, {:error, :badarg}} in results
      assert {:ok, {:ok, _start}} = List.last(results)
    end
  end

  test "calls from a process that didn't open the file", %{path: path} = context do
    other_calls =
      for call <- [
            {:file, :read, [1]},
            {:file, :read_line, []},
            {:file, :position, [0]},
            {:file, :pread, [0, 1]},
            {:file, :close, []}
          ],
          do: {:other_process, call}

    own_calls = [{:file, :read, [1]}]

    for results <- run_in_each_mode(path, other_calls ++ own_calls, context) do
      {from_other, [from_owner]} = Enum.split(results, -1)

      assert Enum.uniq(from_other) == [{:error, :error, :not_on_controlling_process}]
      assert {:ok, {:ok, _start}} = from_owner
    end
  end

  test "the functions of prim_file, called directly", %{path: path} = context do
    calls = [
      {:prim_file, :read, [4]},
      {:prim_file, :read_line, []},
      {:prim_file, :position, [{:cur, 1}]},
      {:prim_file, :pread, [0, 3]},
      {:prim_file, :pread, [[{0, 1}, {100, 1}]]},
      {:prim_file, :advise, [0, 0, :normal]},
      {:prim_file, :write, ["a"]},
      {:prim_file, :close, []},
      {:prim_file, :close, []}
    ]

    opened =
      for modes <- [[], [:read], [:raw, :binary]], do: {:run, [:prim_file, path, modes, calls]}

    for {:ok, {[:prim_file], results}} <- assert_runs_like_beam(opened, context) do
      assert hd(results) == {:ok, {:ok, "line"}}
      assert Enum.at(results, 2) == {:ok, {:ok, 8}}
      assert List.last(results) == {:ok, {:error, :einval}}
    end
  end
end
