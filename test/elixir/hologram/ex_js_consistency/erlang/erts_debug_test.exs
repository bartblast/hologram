defmodule Hologram.ExJsConsistency.Erlang.ErtsDebugTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/erts_debug_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  # Builds an equal term at runtime, since the compiler shares equal literals.
  defp rebuild(term) do
    term
    |> :erlang.term_to_binary()
    |> :erlang.binary_to_term()
  end

  # A PID of another node, in the external term format: there is no other way to make one without a
  # second node.
  defp remote_pid do
    :erlang.binary_to_term(<<131, 88, 119, 6, "a@host", 5::32, 0::32, 7::32>>)
  end

  # A port of another node
  defp remote_port do
    :erlang.binary_to_term(<<131, 120, 119, 6, "a@host", 5::64, 7::32>>)
  end

  describe "same/2" do
    test "the same atom" do
      rebuilt = rebuild(:abc)

      assert :erts_debug.same(:abc, rebuilt) == true
    end

    test "different atoms" do
      assert :erts_debug.same(:abc, :xyz) == false
    end

    test "equal small integers" do
      rebuilt = rebuild(123)

      assert :erts_debug.same(123, rebuilt) == true
    end

    test "different small integers" do
      assert :erts_debug.same(123, 234) == false
    end

    test "integer and equal float" do
      assert :erts_debug.same(1, 1.0) == false
    end

    test "the same float variable" do
      float = rebuild(1.5)

      assert :erts_debug.same(float, float) == true
    end

    test "equal floats built apart" do
      left = rebuild(1.5)
      right = rebuild(1.5)

      assert :erts_debug.same(left, right) == false
    end

    test "empty lists" do
      rebuilt = rebuild([])

      assert :erts_debug.same([], rebuilt) == true
    end

    test "the same list variable" do
      list = rebuild([1, 2])

      assert :erts_debug.same(list, list) == true
    end

    test "equal lists built apart" do
      left = rebuild([1, 2])
      right = rebuild([1, 2])

      assert :erts_debug.same(left, right) == false
    end

    test "tail of a list and the list it was built on" do
      tail = rebuild([1, 2])
      list = [0 | tail]
      list_tail = tl(list)

      assert :erts_debug.same(list_tail, tail) == true
    end

    test "empty tuples built apart" do
      left = rebuild({})
      right = rebuild({})

      assert :erts_debug.same(left, right) == true
    end

    test "the same non-empty tuple variable" do
      tuple = rebuild({1})

      assert :erts_debug.same(tuple, tuple) == true
    end

    test "equal non-empty tuples built apart" do
      left = rebuild({1})
      right = rebuild({1})

      assert :erts_debug.same(left, right) == false
    end

    test "empty and non-empty tuple" do
      assert :erts_debug.same({}, {1}) == false
    end

    test "equal maps built apart" do
      left = rebuild(%{})
      right = rebuild(%{})

      assert :erts_debug.same(left, right) == false
    end

    test "equal binaries built apart" do
      left = rebuild("")
      right = rebuild("")

      assert :erts_debug.same(left, right) == false
    end

    test "equal local pids built apart" do
      left = rebuild(self())
      right = rebuild(self())

      assert :erts_debug.same(left, right) == true
    end

    test "different local pids" do
      other_pid = Process.whereis(:init)

      assert :erts_debug.same(self(), other_pid) == false
    end

    test "equal pids of another node built apart" do
      assert :erts_debug.same(remote_pid(), remote_pid()) == false
    end

    test "equal local ports built apart" do
      port = hd(Port.list())
      left = rebuild(port)
      right = rebuild(port)

      assert :erts_debug.same(left, right) == true
    end

    test "equal ports of another node built apart" do
      assert :erts_debug.same(remote_port(), remote_port()) == false
    end

    test "equal references built apart" do
      ref = make_ref()
      left = rebuild(ref)
      right = rebuild(ref)

      assert :erts_debug.same(left, right) == false
    end

    test "equal external captures built apart" do
      left = rebuild(&:lists.map/2)
      right = rebuild(&:lists.map/2)

      assert :erts_debug.same(left, right) == true
    end

    test "different external captures" do
      assert :erts_debug.same(&:lists.map/2, &:lists.filter/2) == false
    end
  end

  describe "unaligned_bitstring/2" do
    test "binary" do
      assert :erts_debug.unaligned_bitstring("ab", 3) == "ab"
    end

    test "bitstring that isn't a binary" do
      assert :erts_debug.unaligned_bitstring(<<5::3>>, 3) == <<5::3>>
    end

    test "empty binary" do
      assert :erts_debug.unaligned_bitstring("", 3) == ""
    end

    test "lowest offset" do
      assert :erts_debug.unaligned_bitstring("ab", 1) == "ab"
    end

    test "highest offset" do
      assert :erts_debug.unaligned_bitstring("ab", 7) == "ab"
    end

    test "raises ArgumentError if the first argument is not a bitstring" do
      assert_error ArgumentError, "argument error", {:erts_debug, :unaligned_bitstring, [:abc, 1]}
    end

    test "raises ArgumentError if the offset is zero" do
      assert_error ArgumentError, "argument error", {:erts_debug, :unaligned_bitstring, ["ab", 0]}
    end

    test "raises ArgumentError if the offset is negative" do
      assert_error ArgumentError,
                   "argument error",
                   {:erts_debug, :unaligned_bitstring, ["ab", -1]}
    end

    test "raises ArgumentError if the offset is past 7" do
      assert_error ArgumentError, "argument error", {:erts_debug, :unaligned_bitstring, ["ab", 8]}
    end

    test "raises ArgumentError if the offset is not an integer" do
      assert_error ArgumentError,
                   "argument error",
                   {:erts_debug, :unaligned_bitstring, ["ab", 1.0]}
    end

    test "error frame carries args and no error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erts_debug.unaligned_bitstring(arg, 1)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erts_debug, :unaligned_bitstring, [:abc, 1], []}
    end
  end
end
