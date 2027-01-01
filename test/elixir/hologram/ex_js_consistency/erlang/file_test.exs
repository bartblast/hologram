defmodule Hologram.ExJsConsistency.Erlang.FileTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/file_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  require Record

  alias Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module4

  @modified_at {{2026, 7, 1}, {12, 30, 15}}

  @moduletag :consistency
  @moduletag :tmp_dir

  Record.defrecordp(
    :file_info,
    Record.extract(:file_info, from_lib: "kernel/include/file.hrl")
  )

  defp local_time do
    :calendar.universal_time_to_local_time(@modified_at)
  end

  defp unzipped(path) do
    path
    |> File.read!()
    |> :zlib.gunzip()
  end

  setup %{tmp_dir: tmp_dir} do
    dir = tmp_dir <> "/dir"
    path = dir <> "/b.txt"

    File.mkdir_p!(dir <> "/ż")
    File.write!(tmp_dir <> "/ż.txt", "z")
    File.write!(path, <<98, 0, 255>>)
    File.touch!(path, @modified_at)

    [dir: dir, path: path]
  end

  describe "format_error/1" do
    test "badarg" do
      assert :file.format_error(:badarg) == ~c"bad argument"
    end

    test "system_limit" do
      assert :file.format_error(:system_limit) ==
               ~c"a system limit was hit, probably not enough ports"
    end

    test "terminated" do
      assert :file.format_error(:terminated) == ~c"the file server process is terminated"
    end

    test "script that returned no value" do
      assert :file.format_error({1, :file, :undefined_script}) ==
               ~c"no value returned from script"
    end

    test "failed evaluation, with the class" do
      expected =
        Enum.concat([
          [~c"1" | ~c": evaluation failed with reason "],
          [~c"error", ?:, ~c"a" | ~c" and stacktrace "],
          [~c"[]"]
        ])

      assert :file.format_error({1, :file, {:error, :a, []}}) == expected
    end

    test "failed evaluation, without the class" do
      expected =
        Enum.concat([
          [~c"x" | ~c": evaluation failed with reason "],
          [[?{, [~c"a", ?,, ~c"1"], ?}] | ~c" and stacktrace "],
          [[?[, [~c"2"], ?]]]
        ])

      assert :file.format_error({:x, :file, {{:a, 1}, [2]}}) == expected
    end

    test "another reason of the file module" do
      assert :file.format_error({1, :file, :badarg}) == [~c"1", ?:, ?\s, ~c"bad argument"]
    end

    test "module that gives a string" do
      assert :file.format_error({1, Module4, ~c"aż"}) == [~c"1", ?:, ?\s, ~c"aż"]
    end

    test "module that gives an empty string" do
      assert :file.format_error({1, Module4, []}) == [~c"1", ?:, ?\s, []]
    end

    test "module that gives a binary" do
      assert :file.format_error({1, Module4, "aż"}) == [~c"1", ?:, ?\s, ~c"aż"]
    end

    test "module that gives a binary that isn't UTF-8" do
      assert :file.format_error({1, Module4, <<?a, 197>>}) == [~c"1", ?:, ?\s, [?a, 197]]
    end

    test "module that gives a nested list" do
      text = [?a, ["ż", ~c"c", []], <<200>>]

      assert :file.format_error({1, Module4, text}) ==
               [~c"1", ?:, ?\s, [?a, [~c"ż", ~c"c", []], [200]]]
    end

    test "module that gives an improper list with a binary tail" do
      assert :file.format_error({1, Module4, [?a | "bż"]}) == [~c"1", ?:, ?\s, ~c"abż"]
      assert :file.format_error({1, Module4, [?a | <<255>>]}) == [~c"1", ?:, ?\s, [?a, 255]]
    end

    test "module that gives a list with integers that aren't code points" do
      assert :file.format_error({1, Module4, [0x110000, 0xD800, 2 ** 70]}) ==
               [~c"1", ?:, ?\s, [0x110000, 0xD800, 2 ** 70]]
    end

    test "module that gives an atom" do
      assert :file.format_error({1, Module4, :aż}) == [~c"1", ?:, ?\s, ?a, ?ż]
    end

    test "module that gives a deeply nested list" do
      text = Enum.reduce(1..50_000, ~c"a", fn _level, acc -> [acc] end)

      assert :file.format_error({1, Module4, text}) == [~c"1", ?:, ?\s, text]
    end

    test "module that gives a text that can't be printed" do
      for text <- [1, 1.5, %{}, <<1::size(3)>>, [-1], [:a], [[1.5]], [?a | ?b], [?a | :b]] do
        assert_error ArgumentError, "argument error", fn ->
          :file.format_error({1, Module4, text})
        end
      end
    end

    test "module that isn't loaded" do
      expected_msg =
        "function :nomod.format_error/1 is undefined (module :nomod is not available)"

      assert_error UndefinedFunctionError, expected_msg, fn ->
        :file.format_error({1, :nomod, 1})
      end
    end

    test "module that isn't an atom" do
      expected_msg =
        "you attempted to apply a function on 2. Modules (the first argument of apply) must always be an atom"

      assert_error ArgumentError, expected_msg, fn ->
        :file.format_error({1, 2, 3})
      end
    end
  end

  describe "altname/1" do
    @tag :skip_on_windows
    test "path", %{path: path} do
      assert :file.altname(path) == {:error, :enotsup}
    end

    @tag :skip_on_windows
    test "empty path" do
      assert :file.altname("") == {:error, :enotsup}
    end

    test "term that can't be a path" do
      assert :file.altname(1) == {:error, :badarg}
    end
  end

  describe "del_dir/1" do
    test "empty directory", %{dir: dir} do
      path = dir <> "/ż"

      assert :file.del_dir(path) == :ok
      refute File.exists?(path)
    end

    test "charlist path", %{dir: dir} do
      path = dir <> "/ż"
      charlist = String.to_charlist(path)

      assert :file.del_dir(charlist) == :ok
      refute File.exists?(path)
    end

    test "directory with entries", %{dir: dir} do
      assert :file.del_dir(dir) == {:error, :eexist}
    end

    test "file", %{path: path} do
      assert :file.del_dir(path) == {:error, :enotdir}
    end

    test "path that doesn't exist", %{dir: dir} do
      assert :file.del_dir(dir <> "/nonexistent") == {:error, :enoent}
    end

    # Windows gives :enoent for it.
    @tag :skip_on_windows
    test "path under a file", %{path: path} do
      assert :file.del_dir(path <> "/new") == {:error, :enotdir}
    end

    test "empty path" do
      assert :file.del_dir("") == {:error, :enoent}
    end

    test "empty list path" do
      assert :file.del_dir([]) == {:error, :enoent}
    end

    test "binary with a null character", %{dir: dir} do
      assert :file.del_dir(dir <> "/ż\0") == {:error, :badarg}
    end

    test "term that can't be a path" do
      assert :file.del_dir(1) == {:error, :badarg}
    end
  end

  describe "delete/1" do
    test "file", %{path: path} do
      assert :file.delete(path) == :ok
      refute File.exists?(path)
    end

    test "charlist path", %{path: path} do
      charlist = String.to_charlist(path)

      assert :file.delete(charlist) == :ok
      refute File.exists?(path)
    end

    test "directory", %{dir: dir} do
      assert :file.delete(dir <> "/ż") == {:error, :eperm}
    end

    test "path that doesn't exist", %{dir: dir} do
      assert :file.delete(dir <> "/nonexistent") == {:error, :enoent}
    end

    # Windows gives :enoent for it.
    @tag :skip_on_windows
    test "path under a file", %{path: path} do
      assert :file.delete(path <> "/new") == {:error, :enotdir}
    end

    test "empty path" do
      assert :file.delete("") == {:error, :enoent}
    end

    test "empty list path" do
      assert :file.delete([]) == {:error, :enoent}
    end

    test "binary with a null character", %{path: path} do
      assert :file.delete(path <> "\0") == {:error, :badarg}
    end

    test "term that can't be a path" do
      assert :file.delete(1) == {:error, :badarg}
    end
  end

  describe "delete/2" do
    test "file", %{path: path} do
      assert :file.delete(path, []) == :ok
      refute File.exists?(path)
    end

    test "charlist path", %{path: path} do
      charlist = String.to_charlist(path)

      assert :file.delete(charlist, []) == :ok
      refute File.exists?(path)
    end

    test "directory", %{dir: dir} do
      assert :file.delete(dir <> "/ż", []) == {:error, :eperm}
    end

    test "path that doesn't exist", %{dir: dir} do
      assert :file.delete(dir <> "/nonexistent", []) == {:error, :enoent}
    end

    # Windows gives :enoent for it.
    @tag :skip_on_windows
    test "path under a file", %{path: path} do
      assert :file.delete(path <> "/new", []) == {:error, :enotdir}
    end

    test "empty path" do
      assert :file.delete("", []) == {:error, :enoent}
    end

    test "empty list path" do
      assert :file.delete([], []) == {:error, :enoent}
    end

    test "binary with a null character", %{path: path} do
      assert :file.delete(path <> "\0", []) == {:error, :badarg}
    end

    test "term that can't be a path" do
      assert :file.delete(1, []) == {:error, :badarg}
    end
  end

  describe "delete/2, options" do
    test "raw option", %{path: path} do
      assert :file.delete(path, [:raw]) == :ok
      refute File.exists?(path)
    end

    test "unknown option", %{path: path} do
      assert :file.delete(path, [1]) == :ok
      refute File.exists?(path)
    end

    test "error tuple in the options", %{path: path} do
      assert :file.delete(path, [:raw, {:error, :my_reason}]) == {:error, :my_reason}
      assert File.exists?(path)
    end

    test "error tuple in the options, before a term that can't be a path" do
      assert :file.delete(1, [{:error, :my_reason}]) == {:error, :my_reason}
    end

    test "error tuple in an improper list of options", %{path: path} do
      assert :file.delete(path, [{:error, :my_reason} | :raw]) == {:error, :my_reason}
    end

    test "term that can't be a path, raw option" do
      assert :file.delete(1, [:raw]) == {:error, :badarg}
    end

    test "options that aren't a list, before a term that can't be a path" do
      expected_msg = build_function_clause_error_msg(":file.delete/2", [1, :raw])

      assert_error FunctionClauseError, expected_msg, fn ->
        :file.delete(1, :raw)
      end
    end

    test "improper list of options, before a term that can't be a path" do
      expected_msg = build_function_clause_error_msg(":file.check_args/1", [1])

      assert_error FunctionClauseError, expected_msg, fn ->
        :file.delete(1, [:raw | 1])
      end
    end
  end

  describe "get_cwd/0" do
    # The client starts at "/$hologram/files", whereas the server gives its own working directory.
    test "working directory" do
      assert {:ok, cwd} = :file.get_cwd()
      assert is_list(cwd)
    end
  end

  describe "get_cwd/1" do
    @describetag :skip_on_windows

    test "lowercase drive" do
      assert :file.get_cwd(~c"c:") == {:error, :enotsup}
    end

    test "uppercase drive" do
      assert :file.get_cwd(~c"C:") == {:error, :enotsup}
    end

    test "atom drive" do
      assert :file.get_cwd(:"c:") == {:error, :enotsup}
    end

    test "improper list drive with an atom tail" do
      assert :file.get_cwd([?c | :":"]) == {:error, :enotsup}
    end

    test "drive that isn't a letter" do
      assert :file.get_cwd(~c"1:") == {:error, :einval}
    end

    test "drive with the number of a letter plus 65,536" do
      assert :file.get_cwd([65_536 + ?c, ?:]) == {:error, :einval}
    end

    test "letter without a colon" do
      assert :file.get_cwd(~c"cc") == {:error, :einval}
    end

    test "drive with a path" do
      assert :file.get_cwd(~c"c:/") == {:error, :einval}
    end

    test "list with integers that aren't characters" do
      assert :file.get_cwd([-1, ?:]) == {:error, :einval}
    end

    test "empty list" do
      assert :file.get_cwd([]) == {:error, :badarg}
    end

    test "binary" do
      assert :file.get_cwd("c:") == {:error, :badarg}
    end

    test "term that can't be a path" do
      assert :file.get_cwd(1) == {:error, :badarg}
    end
  end

  describe "list_dir/1" do
    test "directory", %{dir: dir} do
      assert {:ok, names} = :file.list_dir(dir)
      assert Enum.sort(names) == [~c"b.txt", ~c"ż"]
    end

    test "empty directory", %{dir: dir} do
      assert :file.list_dir(dir <> "/ż") == {:ok, []}
    end

    test "file", %{path: path} do
      assert :file.list_dir(path) == {:error, :enotdir}
    end

    test "directory that doesn't exist" do
      assert :file.list_dir("nonexistent") == {:error, :enoent}
    end

    test "empty path" do
      assert :file.list_dir("") == {:error, :enoent}
    end

    test "term that can't be a path" do
      assert :file.list_dir(1) == {:error, :badarg}
    end
  end

  describe "list_dir_all/1" do
    test "directory", %{dir: dir} do
      assert {:ok, names} = :file.list_dir_all(dir)
      assert Enum.sort(names) == [~c"b.txt", ~c"ż"]
    end

    test "empty directory", %{dir: dir} do
      assert :file.list_dir_all(dir <> "/ż") == {:ok, []}
    end

    test "file", %{path: path} do
      assert :file.list_dir_all(path) == {:error, :enotdir}
    end

    test "directory that doesn't exist" do
      assert :file.list_dir_all("nonexistent") == {:error, :enoent}
    end

    test "empty path" do
      assert :file.list_dir_all("") == {:error, :enoent}
    end

    test "term that can't be a path" do
      assert :file.list_dir_all(1) == {:error, :badarg}
    end
  end

  describe "make_dir/1" do
    test "new directory", %{dir: dir} do
      path = dir <> "/new"

      assert :file.make_dir(path) == :ok
      assert File.ls!(path) == []
    end

    test "charlist path", %{dir: dir} do
      path = dir <> "/new"
      charlist = String.to_charlist(path)

      assert :file.make_dir(charlist) == :ok
      assert File.exists?(path)
    end

    test "directory", %{dir: dir} do
      assert :file.make_dir(dir) == {:error, :eexist}
    end

    test "file", %{path: path} do
      assert :file.make_dir(path) == {:error, :eexist}
    end

    test "path in a directory that doesn't exist", %{dir: dir} do
      assert :file.make_dir(dir <> "/nonexistent/new") == {:error, :enoent}
    end

    # Windows gives :enoent for it.
    @tag :skip_on_windows
    test "path under a file", %{path: path} do
      assert :file.make_dir(path <> "/new") == {:error, :enotdir}
    end

    test "empty path" do
      assert :file.make_dir("") == {:error, :enoent}
    end

    test "empty list path" do
      assert :file.make_dir([]) == {:error, :enoent}
    end

    test "binary with a null character", %{dir: dir} do
      assert :file.make_dir(dir <> "/new\0") == {:error, :badarg}
    end

    test "term that can't be a path" do
      assert :file.make_dir(1) == {:error, :badarg}
    end
  end

  describe "make_link/2" do
    test "empty link path", %{path: path} do
      assert :file.make_link(path, "") == {:error, :enoent}
    end

    test "empty list link path", %{path: path} do
      assert :file.make_link(path, []) == {:error, :enoent}
    end

    test "both paths empty" do
      assert :file.make_link("", "") == {:error, :enoent}
    end

    test "first path with a null character", %{dir: dir, path: path} do
      assert :file.make_link(path <> "\0", dir <> "/link") == {:error, :badarg}
    end

    test "link path with a null character", %{dir: dir, path: path} do
      assert :file.make_link(path, dir <> "/link\0") == {:error, :badarg}
    end

    test "first path that can't be a path", %{dir: dir} do
      assert :file.make_link(1, dir <> "/link") == {:error, :badarg}
    end

    test "link path that can't be a path", %{path: path} do
      assert :file.make_link(path, 1) == {:error, :badarg}
    end

    test "first path that can't be a path, empty link path" do
      assert :file.make_link(1, "") == {:error, :badarg}
    end

    test "empty first path, link path that can't be a path" do
      assert :file.make_link("", 1) == {:error, :badarg}
    end

    test "empty first path", %{dir: dir} do
      assert :file.make_link("", dir <> "/link") == {:error, :enoent}
    end
  end

  describe "make_symlink/2" do
    test "empty link path", %{path: path} do
      assert :file.make_symlink(path, "") == {:error, :enoent}
    end

    test "empty list link path", %{path: path} do
      assert :file.make_symlink(path, []) == {:error, :enoent}
    end

    test "both paths empty" do
      assert :file.make_symlink("", "") == {:error, :enoent}
    end

    test "first path with a null character", %{dir: dir, path: path} do
      assert :file.make_symlink(path <> "\0", dir <> "/link") == {:error, :badarg}
    end

    test "link path with a null character", %{dir: dir, path: path} do
      assert :file.make_symlink(path, dir <> "/link\0") == {:error, :badarg}
    end

    test "first path that can't be a path", %{dir: dir} do
      assert :file.make_symlink(1, dir <> "/link") == {:error, :badarg}
    end

    test "link path that can't be a path", %{path: path} do
      assert :file.make_symlink(path, 1) == {:error, :badarg}
    end

    test "first path that can't be a path, empty link path" do
      assert :file.make_symlink(1, "") == {:error, :badarg}
    end

    test "empty first path, link path that can't be a path" do
      assert :file.make_symlink("", 1) == {:error, :badarg}
    end
  end

  describe "native_name_encoding/0" do
    test "returns utf8" do
      assert :file.native_name_encoding() == :utf8
    end
  end

  describe "read_file/1" do
    test "binary path", %{path: path} do
      assert :file.read_file(path) == {:ok, <<98, 0, 255>>}
    end

    test "charlist path", %{path: path} do
      charlist = String.to_charlist(path)

      assert :file.read_file(charlist) == {:ok, <<98, 0, 255>>}
    end

    test "atom path" do
      assert {:ok, content} = :file.read_file(:"mix.exs")
      assert content == File.read!("mix.exs")
    end

    test "deep list path", %{dir: dir} do
      path = [String.to_charlist(dir), [:/, ~c"b"], :".txt"]

      assert :file.read_file(path) == {:ok, <<98, 0, 255>>}
    end

    test "improper list path with an atom tail", %{dir: dir} do
      assert :file.read_file([String.to_charlist(dir) | :"/b.txt"]) == {:ok, <<98, 0, 255>>}
    end

    test "path with a letter past U+007F", %{tmp_dir: tmp_dir} do
      path = String.to_charlist(tmp_dir <> "/ż.txt")

      assert :file.read_file(path) == {:ok, "z"}
    end

    test "deeply nested list path", %{tmp_dir: tmp_dir} do
      path =
        Enum.reduce(1..50_000, String.to_charlist(tmp_dir <> "/ż.txt"), fn _level, acc ->
          [acc]
        end)

      assert :file.read_file(path) == {:ok, "z"}
    end

    test "directory", %{dir: dir} do
      assert :file.read_file(dir) == {:error, :eisdir}
    end

    test "path that doesn't exist" do
      assert :file.read_file("nonexistent") == {:error, :enoent}
    end

    test "empty path" do
      assert :file.read_file("") == {:error, :enoent}
    end

    test "binary with a null character", %{path: path} do
      assert :file.read_file(path <> "\0") == {:error, :badarg}
    end

    test "term that can't be a path" do
      assert :file.read_file(1) == {:error, :badarg}
    end
  end

  describe "read_file/2" do
    test "no options", %{path: path} do
      assert :file.read_file(path, []) == {:ok, <<98, 0, 255>>}
    end

    test "raw option", %{path: path} do
      assert :file.read_file(path, [:raw]) == {:ok, <<98, 0, 255>>}
    end

    test "unknown option", %{path: path} do
      assert :file.read_file(path, [1]) == {:ok, <<98, 0, 255>>}
    end

    test "error tuple in the options, before a term that can't be a path" do
      assert :file.read_file(1, [:raw, {:error, :my_reason}]) == {:error, :my_reason}
    end

    test "term that can't be a path" do
      assert :file.read_file(1, [:raw]) == {:error, :badarg}
    end

    test "options that aren't a list" do
      expected_msg = build_function_clause_error_msg(":file.read_file/2", ["/a.txt", :raw])

      assert_error FunctionClauseError, expected_msg, fn ->
        :file.read_file("/a.txt", :raw)
      end
    end

    test "improper list of options" do
      expected_msg = build_function_clause_error_msg(":file.check_args/1", [1])

      assert_error FunctionClauseError, expected_msg, fn ->
        :file.read_file("/a.txt", [:raw | 1])
      end
    end
  end

  describe "read_file_info/1" do
    # The client gives the same permissions to every file and no owner, so only the size, the type, the
    # access and the time are compared.
    test "file", %{path: path} do
      assert {:ok, info} = :file.read_file_info(path)

      assert file_info(info, :size) == 3
      assert file_info(info, :type) == :regular
      assert file_info(info, :access) == :read_write
      assert file_info(info, :mtime) == local_time()
    end

    test "directory", %{dir: dir} do
      assert {:ok, info} = :file.read_file_info(dir)

      assert file_info(info, :type) == :directory
      assert file_info(info, :access) == :read_write
    end

    test "binary path that doesn't exist" do
      assert :file.read_file_info("nonexistent_dir/file") == {:error, :enoent}
    end

    test "binary path that isn't valid UTF-8" do
      assert :file.read_file_info(<<255>>) == {:error, :enoent}
    end

    test "empty binary" do
      assert :file.read_file_info("") == {:error, :enoent}
    end

    test "empty list" do
      assert :file.read_file_info([]) == {:error, :enoent}
    end

    test "binary with a null character" do
      assert :file.read_file_info("a\0b") == {:error, :badarg}
    end

    test "term that can't be a path" do
      assert :file.read_file_info(1) == {:error, :badarg}
    end
  end

  describe "read_file_info/2" do
    test "no options", %{path: path} do
      assert {:ok, info} = :file.read_file_info(path, [])
      assert file_info(info, :mtime) == local_time()
    end

    test "local time", %{path: path} do
      assert {:ok, info} = :file.read_file_info(path, time: :local)
      assert file_info(info, :mtime) == local_time()
    end

    test "universal time", %{path: path} do
      assert {:ok, info} = :file.read_file_info(path, time: :universal)
      assert file_info(info, :mtime) == @modified_at
    end

    test "POSIX time", %{path: path} do
      assert {:ok, info} = :file.read_file_info(path, time: :posix)

      assert file_info(info, :mtime) == :erlang.universaltime_to_posixtime(@modified_at)
    end

    test "several time options, with others", %{path: path} do
      opts = [:raw, 1, {:time, :universal}, {:time, :posix}]

      assert {:ok, info} = :file.read_file_info(path, opts)
      assert file_info(info, :mtime) == @modified_at
    end

    test "time before 1902", %{dir: dir} do
      old_path = Path.join(dir, "old.txt")
      File.write!(old_path, "old")
      File.touch!(old_path, {{1901, 12, 20}, {0, 0, 0}})

      earliest = {{1902, 1, 1}, {0, 0, 0}}

      assert {:ok, local_info} = :file.read_file_info(old_path, time: :local)
      assert file_info(local_info, :mtime) == :erlang.universaltime_to_localtime(earliest)

      assert {:ok, universal_info} = :file.read_file_info(old_path, time: :universal)
      assert file_info(universal_info, :mtime) == earliest

      assert {:ok, posix_info} = :file.read_file_info(old_path, time: :posix)
      assert file_info(posix_info, :mtime) == :erlang.universaltime_to_posixtime(earliest)
    end

    test "unknown time type", %{path: path} do
      assert :file.read_file_info(path, time: :abc) == {:error, :badarg}
    end

    test "time option without a type", %{path: path} do
      assert :file.read_file_info(path, [:time]) == {:error, :badarg}
    end

    test "unknown time type, for a path that doesn't exist" do
      assert :file.read_file_info("nonexistent", [:time]) == {:error, :enoent}
    end

    test "options that aren't a list, before a term that can't be a path" do
      expected_msg = build_function_clause_error_msg(":file.read_file_info/2", [1, :raw])

      assert_error FunctionClauseError, expected_msg, fn ->
        :file.read_file_info(1, :raw)
      end
    end

    test "improper list of options", %{path: path} do
      expected_msg = build_argument_error_msg(2, "not a proper list")

      assert_error ArgumentError, expected_msg, fn ->
        :file.read_file_info(path, [:a | :b])
      end
    end

    test "improper list of options with a time option before its tail", %{path: path} do
      opts = [:raw, {:time, :universal} | :b]

      assert {:ok, info} = :file.read_file_info(path, opts)
      assert file_info(info, :mtime) == @modified_at
    end

    test "improper list of options with raw and no time option", %{path: path} do
      expected_msg =
        build_function_clause_error_msg(":prim_file.proplist_get_value/3", [:time, :b, :local])

      assert_error FunctionClauseError, expected_msg, fn ->
        :file.read_file_info(path, [:raw | :b])
      end
    end

    test "improper list of options, with a term that can't be a path" do
      assert :file.read_file_info(1, [:raw | :b]) == {:error, :badarg}
    end
  end

  describe "read_link_info/1" do
    # The client gives the same permissions to every file and no owner, so only the size, the type, the
    # access and the time are compared.
    test "file", %{path: path} do
      assert {:ok, info} = :file.read_link_info(path)

      assert file_info(info, :size) == 3
      assert file_info(info, :type) == :regular
      assert file_info(info, :access) == :read_write
      assert file_info(info, :mtime) == local_time()
    end

    test "directory", %{dir: dir} do
      assert {:ok, info} = :file.read_link_info(dir)

      assert file_info(info, :type) == :directory
      assert file_info(info, :access) == :read_write
    end

    test "binary path that doesn't exist" do
      assert :file.read_link_info("nonexistent_dir/file") == {:error, :enoent}
    end

    test "binary path that isn't valid UTF-8" do
      assert :file.read_link_info(<<255>>) == {:error, :enoent}
    end

    test "empty binary" do
      assert :file.read_link_info("") == {:error, :enoent}
    end

    test "empty list" do
      assert :file.read_link_info([]) == {:error, :enoent}
    end

    test "binary with a null character" do
      assert :file.read_link_info("a\0b") == {:error, :badarg}
    end

    test "term that can't be a path" do
      assert :file.read_link_info(1) == {:error, :badarg}
    end
  end

  describe "read_link_info/2" do
    test "no options", %{path: path} do
      assert {:ok, info} = :file.read_link_info(path, [])
      assert file_info(info, :mtime) == local_time()
    end

    test "local time", %{path: path} do
      assert {:ok, info} = :file.read_link_info(path, time: :local)
      assert file_info(info, :mtime) == local_time()
    end

    test "universal time", %{path: path} do
      assert {:ok, info} = :file.read_link_info(path, time: :universal)
      assert file_info(info, :mtime) == @modified_at
    end

    test "POSIX time", %{path: path} do
      assert {:ok, info} = :file.read_link_info(path, time: :posix)

      assert file_info(info, :mtime) == :erlang.universaltime_to_posixtime(@modified_at)
    end

    test "several time options, with others", %{path: path} do
      opts = [:raw, 1, {:time, :universal}, {:time, :posix}]

      assert {:ok, info} = :file.read_link_info(path, opts)
      assert file_info(info, :mtime) == @modified_at
    end

    test "time before 1902", %{dir: dir} do
      old_path = Path.join(dir, "old.txt")
      File.write!(old_path, "old")
      File.touch!(old_path, {{1901, 12, 20}, {0, 0, 0}})

      earliest = {{1902, 1, 1}, {0, 0, 0}}

      assert {:ok, local_info} = :file.read_link_info(old_path, time: :local)
      assert file_info(local_info, :mtime) == :erlang.universaltime_to_localtime(earliest)

      assert {:ok, universal_info} = :file.read_link_info(old_path, time: :universal)
      assert file_info(universal_info, :mtime) == earliest

      assert {:ok, posix_info} = :file.read_link_info(old_path, time: :posix)
      assert file_info(posix_info, :mtime) == :erlang.universaltime_to_posixtime(earliest)
    end

    test "unknown time type", %{path: path} do
      assert :file.read_link_info(path, time: :abc) == {:error, :badarg}
    end

    test "time option without a type", %{path: path} do
      assert :file.read_link_info(path, [:time]) == {:error, :badarg}
    end

    test "unknown time type, for a path that doesn't exist" do
      assert :file.read_link_info("nonexistent", [:time]) == {:error, :enoent}
    end

    test "options that aren't a list, before a term that can't be a path" do
      expected_msg = build_function_clause_error_msg(":file.read_link_info/2", [1, :raw])

      assert_error FunctionClauseError, expected_msg, fn ->
        :file.read_link_info(1, :raw)
      end
    end

    test "improper list of options", %{path: path} do
      expected_msg = build_argument_error_msg(2, "not a proper list")

      assert_error ArgumentError, expected_msg, fn ->
        :file.read_link_info(path, [:a | :b])
      end
    end

    test "improper list of options with a time option before its tail", %{path: path} do
      opts = [:raw, {:time, :universal} | :b]

      assert {:ok, info} = :file.read_link_info(path, opts)
      assert file_info(info, :mtime) == @modified_at
    end

    test "improper list of options with raw and no time option", %{path: path} do
      expected_msg =
        build_function_clause_error_msg(":prim_file.proplist_get_value/3", [:time, :b, :local])

      assert_error FunctionClauseError, expected_msg, fn ->
        :file.read_link_info(path, [:raw | :b])
      end
    end

    test "improper list of options, with a term that can't be a path" do
      assert :file.read_link_info(1, [:raw | :b]) == {:error, :badarg}
    end
  end

  describe "read_link/1" do
    @tag :skip_on_windows
    test "binary path of a file" do
      assert :file.read_link("mix.exs") == {:error, :einval}
    end

    @tag :skip_on_windows
    test "charlist path of a file" do
      assert :file.read_link(~c"mix.exs") == {:error, :einval}
    end

    @tag :skip_on_windows
    test "atom path of a file" do
      assert :file.read_link(:"mix.exs") == {:error, :einval}
    end

    @tag :skip_on_windows
    test "deep list path of a file" do
      assert :file.read_link([~c"mi", [~c"x.e", :xs]]) == {:error, :einval}
    end

    @tag :skip_on_windows
    test "improper list path of a file, with an atom tail" do
      assert :file.read_link([:mix | :".exs"]) == {:error, :einval}
    end

    test "binary path that isn't valid UTF-8" do
      assert :file.read_link(<<255>>) == {:error, :enoent}
    end

    test "empty binary" do
      assert :file.read_link("") == {:error, :enoent}
    end

    test "empty list" do
      assert :file.read_link([]) == {:error, :enoent}
    end

    test "binary with a null character" do
      assert :file.read_link("a\0b") == {:error, :badarg}
    end

    test "charlist with a null character" do
      assert :file.read_link(~c"a\0b") == {:error, :badarg}
    end

    test "atom with a null character" do
      assert :file.read_link(:"a\0b") == {:error, :badarg}
    end

    test "list with an integer that isn't a code point" do
      assert :file.read_link([0xD800]) == {:error, :badarg}
    end

    test "list with a binary" do
      assert :file.read_link(["a"]) == {:error, :badarg}
    end

    test "improper list with an integer tail" do
      assert :file.read_link([97 | 98]) == {:error, :badarg}
    end

    test "bitstring that isn't a binary" do
      assert :file.read_link(<<5::size(3)>>) == {:error, :badarg}
    end

    test "term that can't be a path" do
      assert :file.read_link(1) == {:error, :badarg}
    end
  end

  describe "read_link_all/1" do
    @tag :skip_on_windows
    test "binary path of a file" do
      assert :file.read_link_all("mix.exs") == {:error, :einval}
    end

    @tag :skip_on_windows
    test "charlist path of a file" do
      assert :file.read_link_all(~c"mix.exs") == {:error, :einval}
    end

    @tag :skip_on_windows
    test "atom path of a file" do
      assert :file.read_link_all(:"mix.exs") == {:error, :einval}
    end

    @tag :skip_on_windows
    test "deep list path of a file" do
      assert :file.read_link_all([~c"mi", [~c"x.e", :xs]]) == {:error, :einval}
    end

    @tag :skip_on_windows
    test "improper list path of a file, with an atom tail" do
      assert :file.read_link_all([:mix | :".exs"]) == {:error, :einval}
    end

    test "binary path that isn't valid UTF-8" do
      assert :file.read_link_all(<<255>>) == {:error, :enoent}
    end

    test "empty binary" do
      assert :file.read_link_all("") == {:error, :enoent}
    end

    test "empty list" do
      assert :file.read_link_all([]) == {:error, :enoent}
    end

    test "binary with a null character" do
      assert :file.read_link_all("a\0b") == {:error, :badarg}
    end

    test "charlist with a null character" do
      assert :file.read_link_all(~c"a\0b") == {:error, :badarg}
    end

    test "atom with a null character" do
      assert :file.read_link_all(:"a\0b") == {:error, :badarg}
    end

    test "list with an integer that isn't a code point" do
      assert :file.read_link_all([0xD800]) == {:error, :badarg}
    end

    test "list with a binary" do
      assert :file.read_link_all(["a"]) == {:error, :badarg}
    end

    test "improper list with an integer tail" do
      assert :file.read_link_all([97 | 98]) == {:error, :badarg}
    end

    test "bitstring that isn't a binary" do
      assert :file.read_link_all(<<5::size(3)>>) == {:error, :badarg}
    end

    test "term that can't be a path" do
      assert :file.read_link_all(1) == {:error, :badarg}
    end
  end

  describe "set_cwd/1" do
    test "current directory" do
      assert :file.set_cwd(".") == :ok
    end

    test "file", %{path: path} do
      assert :file.set_cwd(path) == {:error, :enotdir}
    end

    test "path that doesn't exist" do
      assert :file.set_cwd("nonexistent") == {:error, :enoent}
    end

    test "empty path" do
      assert :file.set_cwd("") == {:error, :enoent}
    end

    test "binary path that isn't valid UTF-8" do
      assert :file.set_cwd(<<255>>) == {:error, :no_translation}
    end

    test "term that can't be a path" do
      assert :file.set_cwd(1) == {:error, :badarg}
    end
  end

  describe "write_file/2" do
    test "new file", %{dir: dir} do
      path = dir <> "/new.txt"

      assert :file.write_file(path, <<120, 0, 255>>) == :ok
      assert File.read!(path) == <<120, 0, 255>>
    end

    test "existing file", %{path: path} do
      assert :file.write_file(path, "x") == :ok
      assert File.read!(path) == "x"
    end

    test "empty data", %{path: path} do
      assert :file.write_file(path, "") == :ok
      assert File.read!(path) == ""
    end

    test "iolist data", %{path: path} do
      assert :file.write_file(path, [97, ["bc", [100]] | "e"]) == :ok
      assert File.read!(path) == "abcde"
    end

    test "charlist path", %{dir: dir} do
      path = dir <> "/new.txt"
      charlist = String.to_charlist(path)

      assert :file.write_file(charlist, "x") == :ok
      assert File.read!(path) == "x"
    end

    test "directory", %{dir: dir} do
      assert :file.write_file(dir, "x") == {:error, :eisdir}
    end

    test "path in a directory that doesn't exist", %{dir: dir} do
      assert :file.write_file(dir <> "/nonexistent/new.txt", "x") == {:error, :enoent}
    end

    # Windows gives :enoent for it.
    @tag :skip_on_windows
    test "path under a file", %{path: path} do
      assert :file.write_file(path <> "/new.txt", "x") == {:error, :enotdir}
    end

    test "empty path" do
      assert :file.write_file("", "x") == {:error, :enoent}
    end

    test "term that can't be a path" do
      assert :file.write_file(1, "x") == {:error, :badarg}
    end

    test "list that isn't iodata", %{path: path} do
      assert :file.write_file(path, [256]) == {:error, :badarg}
      assert File.read!(path) == <<98, 0, 255>>
    end

    test "term that isn't iodata", %{path: path} do
      assert :file.write_file(path, :abc) == {:error, :badarg}
      assert File.read!(path) == <<98, 0, 255>>
    end

    test "bitstring that isn't a binary", %{path: path} do
      assert :file.write_file(path, <<5::size(3)>>) == {:error, :badarg}
      assert File.read!(path) == <<98, 0, 255>>
    end

    test "data that isn't iodata, before an empty path" do
      assert :file.write_file("", :abc) == {:error, :badarg}
    end
  end

  describe "write_file/3" do
    setup %{dir: dir} do
      [new_path: dir <> "/new.txt"]
    end

    test "no modes, existing file", %{path: path} do
      assert :file.write_file(path, "x", []) == :ok
      assert File.read!(path) == <<120>>
    end

    test "no modes, new file", %{new_path: new_path} do
      assert :file.write_file(new_path, "x", []) == :ok
      assert File.read!(new_path) == "x"
    end

    test "append, existing file", %{path: path} do
      assert :file.write_file(path, "x", [:append]) == :ok
      assert File.read!(path) == <<98, 0, 255, 120>>
    end

    test "append, new file", %{new_path: new_path} do
      assert :file.write_file(new_path, "x", [:append]) == :ok
      assert File.read!(new_path) == "x"
    end

    test "read, existing file", %{path: path} do
      assert :file.write_file(path, "x", [:read]) == :ok
      assert File.read!(path) == <<120, 0, 255>>
    end

    test "read, new file", %{new_path: new_path} do
      assert :file.write_file(new_path, "x", [:read]) == :ok
      assert File.read!(new_path) == "x"
    end

    test "read and append, existing file", %{path: path} do
      assert :file.write_file(path, "x", [:read, :append]) == :ok
      assert File.read!(path) == <<98, 0, 255, 120>>
    end

    test "read and append, new file", %{new_path: new_path} do
      assert :file.write_file(new_path, "x", [:read, :append]) == :ok
      assert File.read!(new_path) == "x"
    end

    test "raw, existing file", %{path: path} do
      assert :file.write_file(path, "x", [:raw]) == :ok
      assert File.read!(path) == <<120>>
    end

    test "raw, new file", %{new_path: new_path} do
      assert :file.write_file(new_path, "x", [:raw]) == :ok
      assert File.read!(new_path) == "x"
    end

    test "raw and append, existing file", %{path: path} do
      assert :file.write_file(path, "x", [:raw, :append]) == :ok
      assert File.read!(path) == <<98, 0, 255, 120>>
    end

    test "raw and append, new file", %{new_path: new_path} do
      assert :file.write_file(new_path, "x", [:raw, :append]) == :ok
      assert File.read!(new_path) == "x"
    end

    test "binary and write, existing file", %{path: path} do
      assert :file.write_file(path, "x", [:binary, :write]) == :ok
      assert File.read!(path) == <<120>>
    end

    test "binary and write, new file", %{new_path: new_path} do
      assert :file.write_file(new_path, "x", [:binary, :write]) == :ok
      assert File.read!(new_path) == "x"
    end

    test "modes that don't matter, existing file", %{path: path} do
      assert :file.write_file(path, "x", [:delayed_write, :read_ahead, :sync]) == :ok
      assert File.read!(path) == <<120>>
    end

    test "modes that don't matter, new file", %{new_path: new_path} do
      assert :file.write_file(new_path, "x", [:delayed_write, :read_ahead, :sync]) == :ok
      assert File.read!(new_path) == "x"
    end

    test "terms that aren't modes, existing file", %{path: path} do
      assert :file.write_file(path, "x", [:abc, 1, {:abc, 1}]) == :ok
      assert File.read!(path) == <<120>>
    end

    test "terms that aren't modes, new file", %{new_path: new_path} do
      assert :file.write_file(new_path, "x", [:abc, 1, {:abc, 1}]) == :ok
      assert File.read!(new_path) == "x"
    end

    test "raw and an error tuple, existing file", %{path: path} do
      assert :file.write_file(path, "x", [:raw, {:error, :my_reason}]) == :ok
      assert File.read!(path) == <<120>>
    end

    test "raw and an error tuple, new file", %{new_path: new_path} do
      assert :file.write_file(new_path, "x", [:raw, {:error, :my_reason}]) == :ok
      assert File.read!(new_path) == "x"
    end

    test "raw and an encoding, existing file", %{path: path} do
      assert :file.write_file(path, "x", [:raw, {:encoding, :abc}]) == :ok
      assert File.read!(path) == <<120>>
    end

    test "raw and an encoding, new file", %{new_path: new_path} do
      assert :file.write_file(new_path, "x", [:raw, {:encoding, :abc}]) == :ok
      assert File.read!(new_path) == "x"
    end

    test "exclusive, new file", %{new_path: new_path} do
      assert :file.write_file(new_path, "x", [:exclusive]) == :ok
      assert File.read!(new_path) == "x"
    end

    test "exclusive, existing file", %{path: path} do
      assert :file.write_file(path, "x", [:exclusive]) == {:error, :eexist}
      assert File.read!(path) == <<98, 0, 255>>
    end

    test "exclusive and append, existing file", %{path: path} do
      assert :file.write_file(path, "x", [:exclusive, :append]) == {:error, :eexist}
      assert File.read!(path) == <<98, 0, 255>>
    end

    test "iolist data", %{path: path} do
      assert :file.write_file(path, [97, "bc"], [:raw]) == :ok
      assert File.read!(path) == "abc"
    end

    test "directory mode", %{new_path: new_path} do
      assert :file.write_file(new_path, "x", [:directory]) == {:error, :einval}
      refute File.exists?(new_path)
    end

    test "directory mode, before an empty path" do
      assert :file.write_file("", "x", [:directory]) == {:error, :einval}
    end

    test "directory mode, after a path with a null character" do
      assert :file.write_file("a\0", "x", [:directory]) == {:error, :badarg}
    end

    test "nothing written with ram", %{new_path: new_path} do
      assert :file.write_file(new_path, "x", [:ram]) == :ok
      refute File.exists?(new_path)
    end

    test "nothing written with ram, read, write, binary", %{new_path: new_path} do
      assert :file.write_file(new_path, "x", [:ram, :read, :write, :binary]) == :ok
      refute File.exists?(new_path)
    end

    test "ram, empty path" do
      assert :file.write_file("", "x", [:ram]) == :ok
    end

    test "ram, path that isn't iodata" do
      assert :file.write_file(:abc, "x", [:ram]) == {:error, :badarg}
    end

    test "ram with a mode it doesn't take", %{new_path: new_path} do
      assert :file.write_file(new_path, "x", [:ram, :append]) == {:error, :badarg}
      refute File.exists?(new_path)
    end

    test "ram and raw", %{path: path} do
      assert_error ArgumentError, "argument error", fn ->
        :file.write_file(path, "x", [:ram, :raw])
      end
    end

    test "error tuple in the modes" do
      modes = [{:encoding, :abc}, {:error, :my_reason}, {:error, :other_reason}]

      assert :file.write_file("", "x", modes) == {:error, :my_reason}
    end

    test "error tuple in the modes, after a term that can't be a path" do
      assert :file.write_file(1, "x", [{:error, :my_reason}]) == {:error, :badarg}
    end

    test "directory, append", %{dir: dir} do
      assert :file.write_file(dir, "x", [:append]) == {:error, :eisdir}
    end

    test "path in a directory that doesn't exist, append", %{dir: dir} do
      path = dir <> "/nonexistent/new.txt"

      assert :file.write_file(path, "x", [:append]) == {:error, :enoent}
    end

    test "empty path, append" do
      assert :file.write_file("", "x", [:append]) == {:error, :enoent}
    end

    test "term that can't be a path, append" do
      assert :file.write_file(1, "x", [:append]) == {:error, :badarg}
    end

    test "directory, raw", %{dir: dir} do
      assert :file.write_file(dir, "x", [:raw]) == {:error, :eisdir}
    end

    test "path in a directory that doesn't exist, raw", %{dir: dir} do
      path = dir <> "/nonexistent/new.txt"

      assert :file.write_file(path, "x", [:raw]) == {:error, :enoent}
    end

    test "empty path, raw" do
      assert :file.write_file("", "x", [:raw]) == {:error, :enoent}
    end

    test "term that can't be a path, raw" do
      assert :file.write_file(1, "x", [:raw]) == {:error, :badarg}
    end

    test "directory, exclusive", %{dir: dir} do
      assert :file.write_file(dir, "x", [:exclusive]) == {:error, :eexist}
    end

    test "term that isn't iodata, append", %{path: path} do
      assert :file.write_file(path, :abc, [:append]) == {:error, :badarg}
      assert File.read!(path) == <<98, 0, 255>>
    end

    test "term that isn't iodata, raw", %{path: path} do
      assert :file.write_file(path, :abc, [:raw]) == {:error, :badarg}
      assert File.read!(path) == <<98, 0, 255>>
    end

    test "term that isn't iodata, ram", %{path: path} do
      assert :file.write_file(path, :abc, [:ram]) == {:error, :badarg}
      assert File.read!(path) == <<98, 0, 255>>
    end

    test "term that isn't iodata, before an error tuple in the modes", %{path: path} do
      assert :file.write_file(path, :abc, [{:error, :my_reason}]) == {:error, :badarg}
    end

    test "modes that aren't a list, before a term that isn't iodata" do
      expected_msg =
        build_function_clause_error_msg(":file.write_file/3", ["/a.txt", :abc, :append])

      assert_error FunctionClauseError, expected_msg, fn ->
        :file.write_file("/a.txt", :abc, :append)
      end
    end

    test "improper list of modes, before a term that isn't iodata", %{path: path} do
      assert_error ArgumentError, build_argument_error_msg(2, "not a proper list"), fn ->
        :file.write_file(path, :abc, [:append | :abc])
      end
    end

    test "improper list of modes with raw", %{path: path} do
      assert_error ArgumentError, build_argument_error_msg(2, "not a proper list"), fn ->
        :file.write_file(path, "x", [:raw | :abc])
      end
    end

    test "improper list of modes with raw, after a term that isn't iodata", %{path: path} do
      assert :file.write_file(path, :abc, [:raw | :abc]) == {:error, :badarg}
    end

    test "encodings, latin1 mode", %{path: path} do
      assert :file.write_file(path, <<97, 127, 128, 255>>, [:latin1]) == :ok
      assert File.read!(path) == <<97, 127, 128, 255>>
    end

    test "encodings, unicode mode", %{path: path} do
      assert :file.write_file(path, <<97, 127, 128, 255>>, [:unicode]) == :ok
      assert File.read!(path) == <<97, 127, 194, 128, 195, 191>>
    end

    test "encodings, latin1", %{path: path} do
      assert :file.write_file(path, <<97, 127, 128, 255>>, encoding: :latin1) == :ok
      assert File.read!(path) == <<97, 127, 128, 255>>
    end

    test "encodings, unicode", %{path: path} do
      assert :file.write_file(path, <<97, 127, 128, 255>>, encoding: :unicode) == :ok
      assert File.read!(path) == <<97, 127, 194, 128, 195, 191>>
    end

    test "encodings, utf8", %{path: path} do
      assert :file.write_file(path, <<97, 127, 128, 255>>, encoding: :utf8) == :ok
      assert File.read!(path) == <<97, 127, 194, 128, 195, 191>>
    end

    test "encodings, utf16", %{path: path} do
      assert :file.write_file(path, <<97, 127, 128, 255>>, encoding: :utf16) == :ok
      assert File.read!(path) == <<0, 97, 0, 127, 0, 128, 0, 255>>
    end

    test "encodings, big-endian utf16", %{path: path} do
      assert :file.write_file(path, <<97, 127, 128, 255>>, encoding: {:utf16, :big}) == :ok
      assert File.read!(path) == <<0, 97, 0, 127, 0, 128, 0, 255>>
    end

    test "encodings, little-endian utf16", %{path: path} do
      assert :file.write_file(path, <<97, 127, 128, 255>>, encoding: {:utf16, :little}) == :ok
      assert File.read!(path) == <<97, 0, 127, 0, 128, 0, 255, 0>>
    end

    test "encodings, utf32", %{path: path} do
      assert :file.write_file(path, <<97, 127, 128, 255>>, encoding: :utf32) == :ok
      assert File.read!(path) == <<97::32, 127::32, 128::32, 255::32>>
    end

    test "encodings, big-endian utf32", %{path: path} do
      assert :file.write_file(path, <<97, 127, 128, 255>>, encoding: {:utf32, :big}) == :ok
      assert File.read!(path) == <<97::32, 127::32, 128::32, 255::32>>
    end

    test "encodings, little-endian utf32", %{path: path} do
      assert :file.write_file(path, <<97, 127, 128, 255>>, encoding: {:utf32, :little}) == :ok
      assert File.read!(path) == <<97::32-little, 127::32-little, 128::32-little, 255::32-little>>
    end

    test "encodings, the last of many encodings", %{path: path} do
      assert :file.write_file(path, <<97, 127, 128, 255>>, [:unicode, {:encoding, :utf16}]) == :ok
      assert File.read!(path) == <<0, 97, 0, 127, 0, 128, 0, 255>>
    end

    test "encodings, latin1 after another encoding", %{path: path} do
      assert :file.write_file(path, <<97, 127, 128, 255>>, [{:encoding, :utf16}, :latin1]) == :ok
      assert File.read!(path) == <<97, 127, 128, 255>>
    end

    test "encodings, an atom that is only an encoding, not a mode", %{path: path} do
      assert :file.write_file(path, <<97, 127, 128, 255>>, [:utf8]) == :ok
      assert File.read!(path) == <<97, 127, 128, 255>>
    end

    test "encodings, raw, which ignores encodings", %{path: path} do
      assert :file.write_file(path, <<97, 127, 128, 255>>, [:raw, :unicode]) == :ok
      assert File.read!(path) == <<97, 127, 128, 255>>
    end

    test "encodings, append", %{path: path} do
      assert :file.write_file(path, <<97, 127, 128, 255>>, [:unicode, :append]) == :ok
      assert File.read!(path) == <<98, 0, 255, 97, 127, 194, 128, 195, 191>>
    end

    test "encodings, no data", %{path: path} do
      assert :file.write_file(path, "", [{:encoding, :utf16}]) == :ok
      assert File.read!(path) == ""
    end

    test "encodings, wrong encoding, unknown name", %{path: path} do
      assert :file.write_file(path, "x", [{:encoding, :abc}]) == {:error, :badarg}
      assert File.read!(path) == <<98, 0, 255>>
    end

    test "encodings, wrong encoding, binary name", %{path: path} do
      assert :file.write_file(path, "x", [{:encoding, "utf8"}]) == {:error, :badarg}
      assert File.read!(path) == <<98, 0, 255>>
    end

    test "encodings, wrong encoding, unknown byte order", %{path: path} do
      assert :file.write_file(path, "x", [{:encoding, {:utf16, :abc}}]) == {:error, :badarg}
      assert File.read!(path) == <<98, 0, 255>>
    end

    test "encodings, wrong encoding, byte order of utf8", %{path: path} do
      assert :file.write_file(path, "x", [{:encoding, {:utf8, :big}}]) == {:error, :badarg}
      assert File.read!(path) == <<98, 0, 255>>
    end

    test "encodings, wrong encoding, tuple with three elements", %{path: path} do
      assert :file.write_file(path, "x", [{:encoding, {:utf16, :big, 1}}]) == {:error, :badarg}
      assert File.read!(path) == <<98, 0, 255>>
    end

    test "encodings, wrong encoding, before a valid one", %{path: path} do
      assert :file.write_file(path, "x", [{:encoding, :abc}, :unicode]) == {:error, :badarg}
    end

    test "encodings, wrong encoding, before an empty path" do
      assert :file.write_file("", "x", [{:encoding, :abc}]) == {:error, :badarg}
    end

    test "compressed, compressed, new file", %{new_path: new_path} do
      assert :file.write_file(new_path, "x", [:compressed]) == :ok
      assert unzipped(new_path) == "x"
    end

    test "compressed, raw, new file", %{new_path: new_path} do
      assert :file.write_file(new_path, "x", [:compressed, :raw]) == :ok
      assert unzipped(new_path) == "x"
    end

    test "compressed, exclusive, new file", %{new_path: new_path} do
      assert :file.write_file(new_path, "x", [:compressed, :exclusive]) == :ok
      assert unzipped(new_path) == "x"
    end

    test "compressed, no data, new file", %{new_path: new_path} do
      assert :file.write_file(new_path, "", [:compressed]) == :ok
      assert unzipped(new_path) == ""
    end

    test "compressed, existing file", %{path: path} do
      assert :file.write_file(path, "x", [:compressed]) == :ok
      assert unzipped(path) == "x"
    end

    test "compressed, an encoding is applied first", %{path: path} do
      assert :file.write_file(path, <<233>>, [:compressed, :unicode]) == :ok
      assert unzipped(path) == <<195, 169>>
    end

    test "compressed, append", %{path: path} do
      assert :file.write_file(path, "x", [:compressed, :append]) == {:error, :einval}
      assert File.read!(path) == <<98, 0, 255>>
    end

    test "compressed, read", %{path: path} do
      assert :file.write_file(path, "x", [:compressed, :read]) == {:error, :einval}
      assert File.read!(path) == <<98, 0, 255>>
    end

    test "compressed, directory mode", %{path: path} do
      assert :file.write_file(path, "x", [:compressed, :directory]) == {:error, :einval}
      assert File.read!(path) == <<98, 0, 255>>
    end

    test "compressed, exclusive, existing file", %{path: path} do
      assert :file.write_file(path, "x", [:compressed, :exclusive]) == {:error, :eexist}
      assert File.read!(path) == <<98, 0, 255>>
    end

    # The BEAM logs the crash of the process that compresses.
    @tag :capture_log
    test "compressed, compressed twice", %{path: path} do
      assert :file.write_file(path, "x", [:compressed, :compressed]) == {:error, :function_clause}
      assert File.read!(path) == <<98, 0, 255>>
    end

    # The BEAM logs the crash of the process that compresses.
    @tag :capture_log
    test "compressed, compressed_one", %{path: path} do
      assert :file.write_file(path, "x", [:compressed_one]) == {:error, :function_clause}
      assert File.read!(path) == <<98, 0, 255>>
    end

    test "compressed, compressed_one, append", %{path: path} do
      assert :file.write_file(path, "x", [:compressed_one, :append]) == {:error, :einval}
      assert File.read!(path) == <<98, 0, 255>>
    end

    # The BEAM logs the crash of the process that compresses.
    @tag :capture_log
    test "compressed, compressed_one, directory mode", %{path: path} do
      assert :file.write_file(path, "x", [:compressed_one, :directory]) ==
               {:error, :function_clause}

      assert File.read!(path) == <<98, 0, 255>>
    end

    # The BEAM logs the crash of the process that compresses.
    @tag :capture_log
    test "compressed, compressed and zstd", %{path: path} do
      assert :file.write_file(path, "x", [:compressed, {:zstd, %{}}]) ==
               {:error, :function_clause}

      assert File.read!(path) == <<98, 0, 255>>
    end

    test "compressed, zstd, append", %{path: path} do
      assert :file.write_file(path, "x", [{:zstd, %{}}, :append]) == {:error, :einval}
      assert File.read!(path) == <<98, 0, 255>>
    end

    test "compressed, zstd with parameters that aren't a map", %{path: path} do
      assert :file.write_file(path, "x", [{:zstd, 1}]) == {:error, :badarg}
      assert File.read!(path) == <<98, 0, 255>>
    end

    test "compressed, compressed_one, after a wrong encoding", %{path: path} do
      assert :file.write_file(path, "x", [:compressed_one, {:encoding, :abc}]) ==
               {:error, :badarg}

      assert File.read!(path) == <<98, 0, 255>>
    end

    test "compressed, empty path" do
      assert :file.write_file("", "x", [:compressed]) == {:error, :enoent}
    end

    test "compressed, append, before an empty path" do
      assert :file.write_file("", "x", [:compressed, :append]) == {:error, :einval}
    end

    test "compressed, append, before a path with a null character" do
      assert :file.write_file("a\0", "x", [:compressed, :append]) == {:error, :einval}
    end

    test "compressed, append, after a term that can't be a path" do
      assert :file.write_file(1, "x", [:compressed, :append]) == {:error, :badarg}
    end

    test "compressed, append and raw, before a term that can't be a path" do
      assert :file.write_file(1, "x", [:compressed, :append, :raw]) == {:error, :einval}
    end
  end
end
