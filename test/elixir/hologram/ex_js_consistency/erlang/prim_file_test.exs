defmodule Hologram.ExJsConsistency.Erlang.PrimFileTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/prim_file_test.mjs
  Always update both together.

  The functions whose names end with _nif are private on the BEAM, so the tests call the ones that call
  them, which turn a raised badarg into {:error, :badarg}.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  # Windows has native names in UTF-16, and other errors.
  @moduletag :skip_on_windows
  @moduletag :tmp_dir

  @modified_at 1_782_909_015

  setup %{tmp_dir: tmp_dir} do
    path = Path.join(tmp_dir, "a.txt")
    dir = Path.join(tmp_dir, "dir")

    File.write!(path, "abcdef")
    File.touch!(path, @modified_at)
    File.mkdir!(dir)

    [dir: dir, open_file: open_file(path, [:read]), path: path]
  end

  defp assert_closed(file, fun, other_args) do
    :prim_file.close(file)

    assert apply(:prim_file, fun, [file | other_args]) == {:error, :einval}
  end

  defp assert_native_badarg(name) do
    assert_error ArgumentError, "argument error", fn ->
      :prim_file.internal_name2native(name)
    end
  end

  # Puts other terms in place of the reference in the record of the file.
  defp assert_wrong_refs(file, fun, other_args) do
    {:file_descriptor, :prim_file, data} = file

    for ref <- [:abc, :atomics.new(1, [])] do
      wrong_file = {:file_descriptor, :prim_file, %{data | handle: ref}}

      assert apply(:prim_file, fun, [wrong_file | other_args]) == {:error, :badarg}
    end
  end

  defp open_file(path, modes) do
    {:ok, file} = :prim_file.open(path, modes)
    file
  end

  describe "advise_nif/4" do
    test "gives ok", %{open_file: file} do
      for advice <- [:dont_need, :no_reuse, :normal, :random, :sequential, :will_need] do
        assert :prim_file.advise(file, 0, 1, advice) == :ok
      end
    end

    test "unknown advice", %{open_file: file} do
      for advice <- [:abc, "normal"] do
        assert :prim_file.advise(file, 0, 1, advice) == {:error, :einval}
      end
    end

    test "numbers out of range", %{open_file: file} do
      for {offset, length} <- [{-1, 1}, {1.0, 1}, {0, -1}, {0, 2 ** 64}] do
        assert :prim_file.advise(file, offset, length, :normal) == {:error, :einval}
      end
    end

    test "args that aren't numbers", %{open_file: file} do
      assert :prim_file.advise(file, :a, 1, :abc) == {:error, :badarg}
      assert :prim_file.advise(file, -1, :a, :normal) == {:error, :badarg}
    end

    test "closed file", %{open_file: file} do
      assert_closed(file, :advise, [:a, 1, 1])
    end

    test "wrong reference", %{open_file: file} do
      assert_wrong_refs(file, :advise, [0, 1, :normal])
    end
  end

  describe "allocate_nif/3" do
    test "numbers out of range", %{open_file: file} do
      for {offset, length} <- [{-1, 1}, {1.0, 1}, {0, 2 ** 64}] do
        assert :prim_file.allocate(file, offset, length) == {:error, :einval}
      end
    end

    test "args that aren't numbers", %{open_file: file} do
      assert :prim_file.allocate(file, :a, 1) == {:error, :badarg}
      assert :prim_file.allocate(file, -1, :a) == {:error, :badarg}
    end

    test "closed file", %{open_file: file} do
      assert_closed(file, :allocate, [:a, 1])
    end

    test "wrong reference", %{open_file: file} do
      assert_wrong_refs(file, :allocate, [0, 1])
    end
  end

  describe "close_nif/1" do
    test "closes the file", %{open_file: file} do
      assert :prim_file.close(file) == :ok
      assert :prim_file.read(file, 1) == {:error, :einval}
    end

    test "closed file", %{open_file: file} do
      assert_closed(file, :close, [])
    end

    test "wrong reference", %{open_file: file} do
      assert_wrong_refs(file, :close, [])
    end
  end

  describe "internal_name2native/1" do
    test "binary" do
      assert :prim_file.internal_name2native("ab") == <<97, 98, 0>>
      assert :prim_file.internal_name2native("ż") == <<197, 188, 0>>
      assert :prim_file.internal_name2native("") == <<0>>
    end

    test "binary that isn't valid UTF-8" do
      assert :prim_file.internal_name2native(<<97, 255>>) == <<97, 255, 0>>
    end

    test "list" do
      assert :prim_file.internal_name2native([]) == <<0>>
      assert :prim_file.internal_name2native(~c"ab") == <<97, 98, 0>>

      assert :prim_file.internal_name2native([0x17C, 0x1F600]) ==
               <<197, 188, 240, 159, 152, 128, 0>>
    end

    test "nested list" do
      assert :prim_file.internal_name2native([97, [98, [], [99]], 100]) == <<97, 98, 99, 100, 0>>
    end

    test "deeply nested list" do
      name = Enum.reduce(1..100_000, [], fn _index, acc -> [acc] end)

      assert :prim_file.internal_name2native(name) == <<0>>
    end

    test "null characters" do
      for name <- ["a\0", "a\0b", [0], [97, 0]] do
        assert_native_badarg(name)
      end
    end

    test "invalid characters" do
      for char <- [-1, 0xD800, 0x110000, 2 ** 70, 1.5, :a, "a"] do
        assert_native_badarg([97, char])
      end
    end

    test "improper list" do
      assert_native_badarg([97 | 98])
    end

    test "other terms" do
      for name <- [:ab, 1, <<1::1, 0::1, 1::1>>] do
        assert_native_badarg(name)
      end
    end
  end

  describe "open_nif/2" do
    test "opens a file", %{path: path} do
      file = open_file(path, [:read])

      assert {:file_descriptor, :prim_file, %{handle: handle}} = file
      assert is_reference(handle)
      assert :prim_file.read(file, 9) == {:ok, "abcdef"}
    end

    test "each opened file has its own position", %{open_file: file, path: path} do
      other = open_file(path, [:read])

      assert :prim_file.read(file, 2) == {:ok, "ab"}
      assert :prim_file.read(other, 1) == {:ok, "a"}
      assert :prim_file.close(other) == :ok
      assert :prim_file.read(file, 1) == {:ok, "c"}
    end

    test "modes that change nothing", %{path: path} do
      open_file(path, [])
      open_file(path, [:abc, :raw, :sync, :skip_type_check])
      open_file(path, [1])
    end

    test "directory", %{dir: dir} do
      assert :prim_file.open(dir, [:read]) == {:error, :eisdir}

      for mode <- [:directory, :skip_type_check] do
        file = open_file(dir, [:read, mode])

        assert :prim_file.read(file, 1) == {:error, :eisdir}
      end
    end

    test "file in directory mode", %{path: path} do
      assert :prim_file.open(path, [:directory]) == {:error, :enotdir}
      assert :prim_file.open(path, [:directory, :skip_type_check]) == {:error, :enotdir}
    end

    test "missing path", %{tmp_dir: tmp_dir} do
      missing_path = Path.join(tmp_dir, "missing.txt")

      assert :prim_file.open(missing_path, []) == {:error, :enoent}
      assert :prim_file.open("", []) == {:error, :enoent}
      assert :prim_file.open(missing_path, [:skip_type_check]) == {:error, :enoent}
    end

    test "path that isn't valid UTF-8" do
      assert :prim_file.open(<<97, 255>>, []) == {:error, :enoent}
    end

    test "modes that aren't a list", %{path: path} do
      assert :prim_file.open(path, :read) == {:error, :badarg}
    end
  end

  describe "pread_nif/3" do
    test "reads from the offset and leaves the position", %{open_file: file} do
      assert :prim_file.pread(file, 1, 2) == {:ok, "bc"}
      assert :prim_file.pread(file, 5, 9) == {:ok, "f"}
      assert :prim_file.read(file, 1) == {:ok, "a"}
    end

    test "nothing to read", %{open_file: file} do
      assert :prim_file.pread(file, 0, 0) == :eof
      assert :prim_file.pread(file, 6, 1) == :eof
      assert :prim_file.pread(file, 2 ** 40, 1) == :eof
    end

    test "numbers out of range", %{open_file: file} do
      for {offset, size} <- [{-1, 1}, {1.0, 1}, {2 ** 63, 1}, {0, -1}, {0, 1.0}] do
        assert :prim_file.pread(file, offset, size) == {:error, :einval}
      end
    end

    test "args that aren't numbers", %{open_file: file} do
      assert :prim_file.pread(file, :a, 1) == {:error, :badarg}
      assert :prim_file.pread(file, -1, :a) == {:error, :badarg}
    end

    test "closed file", %{open_file: file} do
      assert_closed(file, :pread, [:a, 1])
    end

    test "wrong reference", %{open_file: file} do
      assert_wrong_refs(file, :pread, [0, 1])
    end
  end

  describe "pwrite_nif/3" do
    test "gives ebadf", %{open_file: file} do
      assert :prim_file.pwrite(file, 0, ["", "a"]) == {:error, :ebadf}
    end

    test "nothing to write", %{open_file: file} do
      assert :prim_file.pwrite(file, 0, []) == :ok
      assert :prim_file.pwrite(file, 0, [""]) == :ok
    end

    test "offset out of range", %{open_file: file} do
      for offset <- [-1, 1.5, 2 ** 64] do
        assert :prim_file.pwrite(file, offset, ["a"]) == {:error, :einval}
        assert :prim_file.pwrite(file, offset, [""]) == {:error, :einval}
      end
    end

    test "offset that isn't a number", %{open_file: file} do
      assert :prim_file.pwrite(file, :a, ["a"]) == {:error, :badarg}
    end

    test "data that isn't a list of binaries", %{open_file: file} do
      assert :prim_file.pwrite(file, -1, [:a]) == {:error, :badarg}
    end

    test "closed file", %{open_file: file} do
      assert_closed(file, :pwrite, [:a, ["a"]])
    end

    test "wrong reference", %{open_file: file} do
      assert_wrong_refs(file, :pwrite, [0, ["a"]])
    end
  end

  # The compiled function puts the record in a tuple with :ok.
  describe "read_handle_info_nif/1" do
    test "file", %{open_file: file} do
      assert {:ok, info} = :prim_file.read_handle_info(file, time: :posix)

      assert tuple_size(info) == 14
      assert elem(info, 0) == :file_info
      assert elem(info, 1) == 6
      assert elem(info, 2) == :regular
      assert elem(info, 5) == @modified_at
    end

    test "directory", %{dir: dir} do
      file = open_file(dir, [:directory])

      assert {:ok, info} = :prim_file.read_handle_info(file)
      assert elem(info, 2) == :directory
    end

    test "closed file", %{open_file: file} do
      assert_closed(file, :read_handle_info, [])
    end

    test "wrong reference", %{open_file: file} do
      assert_wrong_refs(file, :read_handle_info, [])
    end
  end

  describe "read_nif/2" do
    test "reads the parts one after another", %{open_file: file} do
      assert :prim_file.read(file, 4) == {:ok, "abcd"}
      assert :prim_file.read(file, 4) == {:ok, "ef"}
      assert :prim_file.read(file, 4) == :eof
    end

    test "size out of range", %{open_file: file} do
      for size <- [1.5, 2 ** 64] do
        assert :prim_file.read(file, size) == {:error, :einval}
      end
    end

    test "closed file", %{open_file: file} do
      assert_closed(file, :read, [1])
    end

    test "wrong reference", %{open_file: file} do
      assert_wrong_refs(file, :read, [1])
    end
  end

  describe "seek_nif/3" do
    test "moves the position", %{open_file: file} do
      assert :prim_file.position(file, {:bof, 2}) == {:ok, 2}
      assert :prim_file.read(file, 1) == {:ok, "c"}

      assert :prim_file.position(file, {:cur, 1}) == {:ok, 4}
      assert :prim_file.read(file, 1) == {:ok, "e"}

      assert :prim_file.position(file, {:eof, -1}) == {:ok, 5}
      assert :prim_file.read(file, 1) == {:ok, "f"}
    end

    test "moves past the end", %{open_file: file} do
      position = 2 ** 40

      assert :prim_file.position(file, {:bof, position}) == {:ok, position}
      assert :prim_file.read(file, 1) == :eof
    end

    test "position before the start", %{open_file: file} do
      assert :prim_file.position(file, {:bof, -1}) == {:error, :einval}
      assert :prim_file.position(file, {:bof, -(2 ** 63)}) == {:error, :einval}
      assert :prim_file.position(file, {:eof, -7}) == {:error, :einval}
    end

    test "wrong args", %{open_file: file} do
      for location <- [
            {:bof, 1.0},
            {:bof, 2 ** 63},
            {:bof, -(2 ** 63) - 1},
            {:bof, :a},
            {:abc, 1}
          ] do
        assert :prim_file.position(file, location) == {:error, :badarg}
      end
    end

    test "closed file", %{open_file: file} do
      assert_closed(file, :position, [{:bof, :a}])
    end

    test "wrong reference", %{open_file: file} do
      assert_wrong_refs(file, :position, [{:bof, 0}])
    end
  end

  describe "sync_nif/2" do
    test "gives ok", %{open_file: file} do
      assert :prim_file.sync(file) == :ok
      assert :prim_file.datasync(file) == :ok
    end

    test "closed file", %{open_file: file} do
      assert_closed(file, :sync, [])
    end

    test "wrong reference", %{open_file: file} do
      assert_wrong_refs(file, :sync, [])
    end
  end

  describe "truncate_nif/1" do
    test "gives einval", %{open_file: file} do
      assert :prim_file.truncate(file) == {:error, :einval}
    end

    test "closed file", %{open_file: file} do
      assert_closed(file, :truncate, [])
    end

    test "wrong reference", %{open_file: file} do
      assert_wrong_refs(file, :truncate, [])
    end
  end

  describe "write_nif/2" do
    test "gives ebadf", %{open_file: file} do
      assert :prim_file.write(file, ["", "a"]) == {:error, :ebadf}
    end

    test "nothing to write", %{open_file: file} do
      assert :prim_file.write(file, []) == :ok
      assert :prim_file.write(file, ["", ""]) == :ok
    end

    test "closed file", %{open_file: file} do
      assert_closed(file, :write, [["a"]])
    end

    test "wrong reference", %{open_file: file} do
      assert_wrong_refs(file, :write, [["a"]])
    end
  end
end
