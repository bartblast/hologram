defmodule Hologram.Compiler.Bytecode.Differential.FileStreamsTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  # What the calls reach besides the test module.
  @otp_modules [
    ArgumentError,
    Enum,
    Enumerable,
    Enumerable.File.Stream,
    Enumerable.Function,
    Enumerable.List,
    Enumerable.Stream,
    ErlangError,
    File,
    File.Error,
    File.Stat,
    File.Stream,
    Inspect,
    Inspect.Algebra,
    Inspect.Atom,
    Inspect.Integer,
    Inspect.Opts,
    IO,
    Kernel,
    Keyword,
    List,
    Path,
    Stream,
    Stream.Reducers,
    String,
    String.Chars,
    String.Chars.Atom,
    String.Chars.BitString,
    :binary,
    :elixir_utils,
    :erl_posix_msg,
    :erlang,
    :erpc,
    :file,
    :filename,
    :lists,
    :prim_buffer,
    :prim_file,
    :proplists,
    :raw_file_io,
    :raw_file_io_list,
    :unicode
  ]

  # Each call gives the result of a function of Enum on a stream, which is made in the call, and its
  # File.Stream struct as the calls of the test see it.
  @source ~S"""
  -module(file_streams_test_calls).
  -export([default/2, lazy/1, other_node/2, stream/4, struct/3, twice/1]).

  stream(Path, LineOrBytes, Modes, Call) ->
      enum('Elixir.File':'stream!'(Path, LineOrBytes, Modes), Call).

  default(Path, Call) -> enum('Elixir.File':'stream!'(Path), Call).

  enum(Stream, {Function, Args}) -> apply('Elixir.Enum', Function, [Stream | Args]).

  struct(Path, LineOrBytes, Modes) ->
      maps:remove(node, 'Elixir.File':'stream!'(Path, LineOrBytes, Modes)).

  other_node(Path, Call) ->
      enum(('Elixir.File':'stream!'(Path))#{node := 'other@nohost'}, Call).

  lazy(Path) ->
      Upcased = 'Elixir.Stream':map('Elixir.File':'stream!'(Path), fun(Line) -> {line, Line} end),
      Numbered = 'Elixir.Stream':with_index(Upcased),
      'Elixir.Enum':take(Numbered, 2).

  twice(Path) ->
      Stream = 'Elixir.File':'stream!'(Path, 3),
      'Elixir.Enum':zip(Stream, Stream).
  """

  # By the name of the file. The long one doesn't fit in what a stream reads ahead, 64 KB, and has lines
  # that go past the ends of the parts.
  @files %{
    "bom_utf16_be.txt" => <<254, 255, 0, ?a, 0, ?\n>>,
    "bom_utf16_le.txt" => <<255, 254, ?a, 0, ?\n, 0>>,
    "bom_utf8.txt" => "\uFEFFline 1\nline 2\n",
    "crlf.txt" => "line 1\r\nline 2\r\n\r\nlast",
    "empty.txt" => "",
    "lines.txt" => "line 1\nline 2\n\nżółć 😀\nlast",
    "long.txt" => String.duplicate(String.duplicate("a", 99) <> "\n", 1_400) <> "last",
    "newline.txt" => "\n",
    "short.txt" => "ab"
  }

  @moduletag :skip_on_windows
  @moduletag :tmp_dir

  setup_all do
    opts = otp_module_opts(@otp_modules)
    ported = opts[:ported] ++ c_functions(:prim_file)

    [binary: compile_erlang(@source), opts: Keyword.put(opts, :ported, ported)]
  end

  setup %{tmp_dir: tmp_dir} do
    dir =
      tmp_dir
      |> Path.join("files")
      |> Path.relative_to_cwd()

    File.mkdir_p!("#{dir}/dir")
    for {name, content} <- @files, do: File.write!("#{dir}/#{name}", content)

    [dir: dir]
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

  # The calls of the function on a stream of each file, for each of the modes.
  defp stream_calls(dir, line_or_bytes, modes, call) do
    for name <- Map.keys(@files),
        line_or_bytes <- line_or_bytes,
        modes <- modes,
        do: {:stream, ["#{dir}/#{name}", line_or_bytes, modes, call]}
  end

  test "by line", %{dir: dir} = context do
    calls =
      [{:default, ["#{dir}/lines.txt", {:to_list, []}]}] ++
        stream_calls(dir, [:line], [[]], {:to_list, []})

    results = assert_runs_like_beam(calls, context)

    lines = ["line 1\n", "line 2\n", "\n", "żółć 😀\n", "last"]

    assert hd(results) == {:ok, lines}
    assert Enum.count(results, &(&1 == {:ok, lines})) == 2

    assert Enum.any?(
             results,
             &match?({:ok, [_line | _lines] = all} when length(all) == 1_401, &1)
           )

    # A line read by File.stream!/1 ends with \n also in a file with \r\n.
    assert {:ok, ["line 1\n", "line 2\n", "\n", "last"]} in results
  end

  test "by bytes", %{dir: dir} = context do
    results =
      dir
      |> stream_calls([1, 3, 1_000, 100_000], [[]], {:to_list, []})
      |> Enum.reject(fn {:stream, [path, bytes, _modes, _call]} ->
        bytes < 1_000 and String.ends_with?(path, "long.txt")
      end)
      |> assert_runs_like_beam(context)

    assert {:ok, []} in results
    assert {:ok, ["a", "b"]} in results

    assert Enum.any?(results, fn {:ok, parts} ->
             Enum.map(parts, &byte_size/1) == [100_000, 40_004]
           end)
  end

  test "the modes of a stream", %{dir: dir} = context do
    modes = [
      [:trim_bom],
      [read_offset: 2],
      [read_offset: 100],
      [:trim_bom, read_offset: 1],
      [read_ahead: false],
      [read_ahead: 5],
      [read_ahead: 100_000],
      [:read],
      [:binary],
      [:delayed_write],
      [:append],
      [:write, :trim_bom]
    ]

    results =
      dir
      |> stream_calls([:line, 1_000], modes, {:to_list, []})
      |> assert_runs_like_beam(context)

    assert Enum.all?(results, &match?({:ok, _parts}, &1))
    assert {:ok, ["line 1\n", "line 2\n"]} in results
    assert {:ok, ["ine 1\n", "line 2\n"]} in results
  end

  test "Enum.count/1", %{dir: dir} = context do
    modes = [[], [:trim_bom], [read_offset: 3], [:trim_bom, read_offset: 3], [read_ahead: false]]

    results =
      dir
      |> stream_calls([:line, 1, 3, 1_000], modes, {:count, []})
      |> assert_runs_like_beam(context)

    assert {:ok, 0} in results

    # Elixir 1.19 doesn't count the last line when it has no newline.
    assert Enum.any?(results, &(&1 in [{:ok, 1_400}, {:ok, 1_401}]))

    assert {:ok, 140_004} in results
  end

  test "only the start of a stream", %{dir: dir} = context do
    calls =
      for name <- ["lines.txt", "long.txt"],
          line_or_bytes <- [:line, 10],
          call <- [{:take, [2]}, {:at, [1]}, {:member?, ["line 1\n"]}, {:slice, [1, 2]}],
          do: {:stream, ["#{dir}/#{name}", line_or_bytes, [], call]}

    results = assert_runs_like_beam(calls, context)

    assert {:ok, ["line 1\n", "line 2\n"]} in results
    assert {:ok, true} in results
  end

  test "a stream that goes through other streams, or is read twice at once",
       %{dir: dir} = context do
    path = "#{dir}/lines.txt"

    assert assert_runs_like_beam([{:lazy, [path]}, {:twice, ["#{dir}/short.txt"]}], context) == [
             {:ok, [{{:line, "line 1\n"}, 0}, {{:line, "line 2\n"}, 1}]},
             {:ok, [{"ab", "ab"}]}
           ]
  end

  # It's read only when the stream is, so making one doesn't raise.
  test "a path that can't be read", %{dir: dir} = context do
    paths = ["#{dir}/missing.txt", "#{dir}/dir", "#{dir}/lines.txt/a.txt", "a\0.txt", ""]

    made = for path <- paths, do: {:struct, [path, :line, []]}

    # Counting a directory by bytes gives what its size does, which is up to the system.
    read =
      for path <- paths,
          line_or_bytes <- [:line, 3],
          call <- [{:to_list, []}, {:count, []}],
          {path, line_or_bytes, call} != {"#{dir}/dir", 3, {:count, []}},
          do: {:stream, [path, line_or_bytes, [], call]}

    {made_results, read_results} =
      (made ++ read)
      |> assert_runs_like_beam(context)
      |> Enum.split(length(made))

    assert Enum.all?(made_results, &match?({:ok, %{__struct__: File.Stream}}, &1))

    for reason <- [:enoent, :eisdir, :enotdir, :badarg] do
      assert Enum.any?(
               read_results,
               &match?({:error, :error, %File.Error{action: "stream", reason: ^reason}}, &1)
             )
    end
  end

  test "a negative offset and modes that aren't known", %{dir: dir} = context do
    path = "#{dir}/lines.txt"

    calls =
      for modes <- [[read_offset: -1], [:abc], [1]],
          do: {:stream, [path, :line, modes, {:to_list, []}]}

    results = assert_runs_like_beam(calls, context)

    assert [{:error, :error, %ArgumentError{}}, {:ok, lines}, {:ok, lines}] = results
  end

  # Like one made on the server and read on the client.
  test "a stream of another node", %{dir: dir} = context do
    calls =
      for call <- [{:to_list, []}, {:count, []}],
          do: {:other_node, ["#{dir}/lines.txt", call]}

    error = {:error, :error, {:erpc, :noconnection}}
    assert assert_runs_like_beam(calls, context) == [error, error]
  end
end
