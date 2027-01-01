defmodule Hologram.ExJsConsistency.Erlang.PrimBufferTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/prim_buffer_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  # Large enough to be queued as chunks of their own.
  @large_a String.duplicate("a", 3_000)
  @large_b String.duplicate("b", 3_000)

  @invalid_sizes [-1, 7, 2 ** 65, 1.0, :abc]

  setup do
    [buffer: :prim_buffer.new()]
  end

  # The function that raises can be a private one the given function calls.
  defp assert_badarg(fun, args, raising_fun \\ nil) do
    [frame | _rest] =
      try do
        apply(:prim_buffer, fun, args)
        flunk("expected an error")
      rescue
        ArgumentError -> __STACKTRACE__
      end

    raising_args = if raising_fun == :peek_head, do: [hd(args)], else: args

    assert frame == {:prim_buffer, raising_fun || fun, raising_args, []}
  end

  defp assert_wrong_refs(fun, other_args, raising_fun \\ nil) do
    for ref <- [:abc, make_ref(), :atomics.new(1, [])] do
      assert_badarg(fun, [ref | other_args], raising_fun)
    end
  end

  # Reads the whole buffer, and returns the byte size of each of its chunks. The last 64 bytes are read as
  # one chunk.
  defp take_chunk_sizes(buffer) do
    buffer
    |> :prim_buffer.read_iovec(:prim_buffer.size(buffer))
    |> Enum.map(&byte_size/1)
  end

  # A private function, which read/2 calls for up to 64 bytes.
  describe "copying_read/2" do
    test "reads from the front of the buffer", %{buffer: buffer} do
      :prim_buffer.write(buffer, ["abc", "def"])

      assert :prim_buffer.read(buffer, 2) == "ab"
      assert :prim_buffer.read(buffer, 4) == "cdef"
      assert :prim_buffer.size(buffer) == 0
    end

    test "reads across chunks", %{buffer: buffer} do
      :prim_buffer.write(buffer, ["xyz"])
      :prim_buffer.write(buffer, [@large_a, @large_b])
      :prim_buffer.skip(buffer, 2_999)

      assert :prim_buffer.read(buffer, 5) == "aaaab"
      assert :prim_buffer.size(buffer) == 2_999
    end

    test "doesn't share the bytes of the chunk", %{buffer: buffer} do
      :prim_buffer.write(buffer, [@large_a])

      binary = :prim_buffer.read(buffer, 1)

      assert :binary.referenced_byte_size(binary) == 1
    end

    test "reads no bytes", %{buffer: buffer} do
      assert :prim_buffer.read(buffer, 0) == ""
    end

    test "raises ArgumentError and keeps the bytes if the size is not valid", %{buffer: buffer} do
      :prim_buffer.write(buffer, ["abcdef"])

      for size <- [-1, 7, 1.0] do
        assert_badarg(:read, [buffer, size], :copying_read)
      end

      assert :prim_buffer.size(buffer) == 6
    end

    test "raises ArgumentError if the first argument is not a reference of a buffer" do
      assert_wrong_refs(:read, [0], :copying_read)
    end
  end

  describe "find_byte_index/2" do
    test "finds the first occurrence", %{buffer: buffer} do
      :prim_buffer.write(buffer, ["abcabc"])

      assert :prim_buffer.find_byte_index(buffer, ?a) == {:ok, 0}
      assert :prim_buffer.find_byte_index(buffer, ?c) == {:ok, 2}
    end

    test "finds a byte in a later chunk", %{buffer: buffer} do
      :prim_buffer.write(buffer, ["xyz"])
      :prim_buffer.write(buffer, [@large_a, @large_b])
      :prim_buffer.write(buffer, ["c"])

      assert :prim_buffer.find_byte_index(buffer, ?b) == {:ok, 3_003}
      assert :prim_buffer.find_byte_index(buffer, ?c) == {:ok, 6_003}
    end

    test "counts from the current front of the buffer", %{buffer: buffer} do
      :prim_buffer.write(buffer, ["abcabc"])
      :prim_buffer.skip(buffer, 1)

      assert :prim_buffer.find_byte_index(buffer, ?a) == {:ok, 2}
    end

    test "returns :not_found if the byte isn't in the buffer", %{buffer: buffer} do
      assert :prim_buffer.find_byte_index(buffer, ?a) == :not_found

      :prim_buffer.write(buffer, ["abc"])

      assert :prim_buffer.find_byte_index(buffer, 0) == :not_found
      assert :prim_buffer.find_byte_index(buffer, 255) == :not_found
    end

    test "raises ArgumentError if the second argument is not a byte", %{buffer: buffer} do
      for needle <- [-1, 256, 2 ** 65, 1.0, :abc] do
        assert_badarg(:find_byte_index, [buffer, needle])
      end
    end

    test "raises ArgumentError if the first argument is not a reference of a buffer" do
      assert_wrong_refs(:find_byte_index, [0])
    end
  end

  describe "new/0" do
    test "returns a reference of an empty buffer", %{buffer: buffer} do
      assert is_reference(buffer)
      assert :prim_buffer.size(buffer) == 0
    end

    test "returns a different buffer each time", %{buffer: buffer} do
      :prim_buffer.write(buffer, ["abc"])

      assert :prim_buffer.size(:prim_buffer.new()) == 0
    end
  end

  # A private function, which read_iovec/2 calls for more than 64 bytes. It gives the chunks the function
  # returns.
  describe "peek_head/1" do
    test "returns the first chunk", %{buffer: buffer} do
      :prim_buffer.write(buffer, [@large_a, @large_b])

      assert :prim_buffer.read_iovec(buffer, 6_000) == [@large_a, @large_b]
    end

    test "returns what is left of the first chunk", %{buffer: buffer} do
      :prim_buffer.write(buffer, [@large_a, @large_b])
      :prim_buffer.skip(buffer, 2_999)

      assert :prim_buffer.read_iovec(buffer, 3_001) == ["a", @large_b]
    end

    test "returns small writes joined", %{buffer: buffer} do
      text = String.duplicate("ab", 50)
      :prim_buffer.write(buffer, [text, "cd"])
      :prim_buffer.write(buffer, ["ef"])

      assert :prim_buffer.read_iovec(buffer, 104) == [text <> "cdef"]
    end

    test "isn't changed by a later write", %{buffer: buffer} do
      text = String.duplicate("ab", 50)
      :prim_buffer.write(buffer, [text])
      iovec = :prim_buffer.read_iovec(buffer, 100)
      :prim_buffer.write(buffer, ["def"])

      assert iovec == [text]
    end

    test "raises ArgumentError if the buffer is empty", %{buffer: buffer} do
      assert_badarg(:read_iovec, [buffer, 65], :peek_head)
    end

    test "raises ArgumentError if the first argument is not a reference of a buffer" do
      assert_wrong_refs(:read_iovec, [65], :peek_head)
    end
  end

  describe "size/1" do
    test "returns the number of bytes left in the buffer", %{buffer: buffer} do
      :prim_buffer.write(buffer, ["abc", @large_a])
      assert :prim_buffer.size(buffer) == 3_003

      :prim_buffer.write(buffer, ["de"])
      assert :prim_buffer.size(buffer) == 3_005

      :prim_buffer.skip(buffer, 3_004)
      assert :prim_buffer.size(buffer) == 1
    end

    test "raises ArgumentError if the first argument is not a reference of a buffer" do
      assert_wrong_refs(:size, [])
    end
  end

  describe "skip/2" do
    test "removes bytes across chunks", %{buffer: buffer} do
      :prim_buffer.write(buffer, [@large_a, @large_b])

      assert :prim_buffer.skip(buffer, 3_001) == :ok
      assert :prim_buffer.size(buffer) == 2_999
      assert :prim_buffer.find_byte_index(buffer, ?b) == {:ok, 0}
    end

    test "removes all the bytes", %{buffer: buffer} do
      :prim_buffer.write(buffer, ["abc"])

      assert :prim_buffer.skip(buffer, 3) == :ok
      assert :prim_buffer.size(buffer) == 0
    end

    test "removes no bytes", %{buffer: buffer} do
      :prim_buffer.write(buffer, ["abc"])

      assert :prim_buffer.skip(buffer, 0) == :ok
      assert :prim_buffer.size(buffer) == 3
    end

    test "raises ArgumentError and keeps the bytes if the size is not valid", %{buffer: buffer} do
      :prim_buffer.write(buffer, ["abcdef"])

      for size <- @invalid_sizes do
        assert_badarg(:skip, [buffer, size])
      end

      assert :prim_buffer.size(buffer) == 6
    end

    test "raises ArgumentError if the first argument is not a reference of a buffer" do
      assert_wrong_refs(:skip, [0])
    end
  end

  describe "try_lock/1" do
    test "locks a buffer that isn't locked", %{buffer: buffer} do
      assert :prim_buffer.try_lock(buffer) == :acquired
    end

    test "returns :busy for a locked buffer", %{buffer: buffer} do
      :prim_buffer.try_lock(buffer)

      assert :prim_buffer.try_lock(buffer) == :busy
    end

    test "raises ArgumentError if the first argument is not a reference of a buffer" do
      assert_wrong_refs(:try_lock, [])
    end
  end

  describe "unlock/1" do
    test "unlocks a locked buffer", %{buffer: buffer} do
      :prim_buffer.try_lock(buffer)

      assert :prim_buffer.unlock(buffer) == :ok
      assert :prim_buffer.try_lock(buffer) == :acquired
    end

    test "raises ErlangError if the buffer isn't locked", %{buffer: buffer} do
      assert_error ErlangError,
                   "Erlang error: :lock_order_violation",
                   {:prim_buffer, :unlock, [buffer]}
    end

    test "raises ArgumentError if the first argument is not a reference of a buffer" do
      assert_wrong_refs(:unlock, [])
    end
  end

  describe "write/2" do
    test "writes to the back of the buffer", %{buffer: buffer} do
      assert :prim_buffer.write(buffer, ["abc"]) == :ok
      assert :prim_buffer.write(buffer, ["", "def"]) == :ok
      assert :prim_buffer.read(buffer, 6) == "abcdef"
    end

    test "writes an empty list", %{buffer: buffer} do
      assert :prim_buffer.write(buffer, []) == :ok
      assert :prim_buffer.size(buffer) == 0
    end

    test "joins small writes up to 2047 bytes", %{buffer: buffer} do
      part = String.duplicate("a", 1_000)
      :prim_buffer.write(buffer, [part])
      :prim_buffer.write(buffer, [part, String.duplicate("a", 47)])
      :prim_buffer.write(buffer, ["a"])

      assert take_chunk_sizes(buffer) == [2_047, 1]
    end

    test "keeps large writes apart, without the empty binaries", %{buffer: buffer} do
      :prim_buffer.write(buffer, [String.duplicate("a", 1_100)])
      :prim_buffer.write(buffer, [String.duplicate("a", 1_000), "", String.duplicate("a", 100)])
      :prim_buffer.write(buffer, ["a"])

      assert take_chunk_sizes(buffer) == [1_100, 1_000, 100, 1]
    end

    test "joins a write of less than 1024 bytes that doesn't fit with the later ones", %{
      buffer: buffer
    } do
      for size <- [1_500, 1_023, 100] do
        :prim_buffer.write(buffer, [String.duplicate("a", size)])
      end

      assert take_chunk_sizes(buffer) == [1_500, 1_123]
    end

    test "keeps a write of 1024 bytes that doesn't fit apart", %{buffer: buffer} do
      for size <- [1_500, 1_024, 100] do
        :prim_buffer.write(buffer, [String.duplicate("a", size)])
      end

      assert take_chunk_sizes(buffer) == [1_500, 1_024, 100]
    end

    test "writes long lists in batches of 64 binaries", %{buffer: buffer} do
      part = String.duplicate("a", 40)
      :prim_buffer.write(buffer, List.duplicate(part, 66))

      {full_batch_sizes, rest} =
        buffer
        |> take_chunk_sizes()
        |> Enum.split(64)

      assert full_batch_sizes == List.duplicate(40, 64)
      assert rest == [80]
    end

    test "writes a binary that starts inside a byte", %{buffer: buffer} do
      <<_bit::1, binary::binary-size(1), _rest::bitstring>> = <<0b101100001011::12>>
      :prim_buffer.write(buffer, [binary])

      assert :prim_buffer.read(buffer, 1) == <<0b01100001>>
    end

    test "raises ArgumentError and writes nothing if the second argument is not a list of binaries",
         %{buffer: buffer} do
      iovecs = [
        "abc",
        :abc,
        ["abc", :abc],
        ["abc", ["abc"]],
        ["abc", <<5::3>>],
        ["abc" | "abc"]
      ]

      for iovec <- iovecs do
        assert_badarg(:write, [buffer, iovec])
      end

      assert :prim_buffer.size(buffer) == 0
    end

    test "keeps the batches written before the one with a wrong item", %{buffer: buffer} do
      items = List.duplicate("ab", 64)

      assert_badarg(:write, [buffer, Enum.concat(items, [:abc])])
      assert :prim_buffer.size(buffer) == 128

      assert_badarg(:write, [buffer, items ++ :abc])
      assert :prim_buffer.size(buffer) == 128
    end

    test "raises ArgumentError if the first argument is not a reference of a buffer" do
      assert_wrong_refs(:write, [[]])
    end
  end
end
