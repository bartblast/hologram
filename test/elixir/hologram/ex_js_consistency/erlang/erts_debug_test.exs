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
  defp remote_pid(node \\ :a@host) do
    name = Atom.to_string(node)

    :erlang.binary_to_term(<<131, 88, 119, byte_size(name), name::binary, 5::32, 0::32, 7::32>>)
  end

  # A port of another node
  defp remote_port(node \\ :a@host) do
    name = Atom.to_string(node)

    :erlang.binary_to_term(<<131, 120, 119, byte_size(name), name::binary, 5::64, 7::32>>)
  end

  describe "flat_size/1" do
    defp assert_flat_size(term, expected) do
      size =
        term
        |> wrap_term()
        |> :erts_debug.flat_size()

      assert size == expected
    end

    # The lower bound of the BEAM's erts_debug_SUITE for a map with integer keys and values.
    defp map_size_lower_bound(size) do
      2 + 17 * div(size - 1, 15) + 2 * size
    end

    # A reference of another node with the given number of 32-bit ids.
    defp remote_ref(id_count, node \\ :a@host) do
      ids = :binary.copy(<<1::32>>, id_count)
      name = Atom.to_string(node)

      :erlang.binary_to_term(
        <<131, 90, id_count::16, 119, byte_size(name), name::binary, 7::32, ids::binary>>
      )
    end

    test "atom" do
      assert_flat_size(:abc, 0)
    end

    test "small integer" do
      assert_flat_size(42, 0)
    end

    test "highest integer that takes no words" do
      assert_flat_size(2 ** 59 - 1, 0)
    end

    test "lowest integer that takes no words" do
      assert_flat_size(-(2 ** 59), 0)
    end

    test "lowest positive integer that takes words" do
      assert_flat_size(2 ** 59, 2)
    end

    test "highest negative integer that takes words" do
      assert_flat_size(-(2 ** 59) - 1, 2)
    end

    test "highest integer of one 64-bit word" do
      assert_flat_size(2 ** 64 - 1, 2)
    end

    test "lowest integer of two 64-bit words" do
      assert_flat_size(2 ** 64, 3)
    end

    test "negative integer of one 64-bit word" do
      assert_flat_size(-(2 ** 64) + 1, 2)
    end

    test "negative integer of two 64-bit words" do
      assert_flat_size(-(2 ** 64), 3)
    end

    test "float" do
      assert_flat_size(1.5, 2)
    end

    test "empty list" do
      assert_flat_size([], 0)
    end

    test "list" do
      assert_flat_size([1, 2], 4)
    end

    test "improper list" do
      assert_flat_size([:a | :b], 2)
    end

    test "improper list with a tail that takes words" do
      assert_flat_size([:a | 1.5], 4)
    end

    test "list with a big integer in its head and tail" do
      assert_flat_size([2 ** 64 | 2 ** 59], 7)
    end

    test "empty tuple" do
      assert_flat_size({}, 0)
    end

    test "tuple" do
      assert_flat_size({:a, :b}, 3)
    end

    test "tuple holding a list" do
      assert_flat_size({:a, [:b, :c]}, 7)
    end

    test "empty map" do
      assert_flat_size(%{}, 3)
    end

    test "map" do
      assert_flat_size(%{b: 2, c: 3}, 8)
    end

    test "map with a key and a value that take words" do
      assert_flat_size(%{1.5 => [1]}, 10)
    end

    test "map of 32 keys" do
      assert_flat_size(Map.new(1..32, &{&1, &1}), 68)
    end

    test "empty binary" do
      assert_flat_size("", 2)
    end

    test "binary of one 64-bit word" do
      assert_flat_size("12345678", 3)
    end

    test "binary of two 64-bit words" do
      assert_flat_size("123456789", 4)
    end

    test "bitstring that isn't a binary" do
      assert_flat_size(<<5::3>>, 3)
    end

    test "bitstring of 512 bits" do
      assert_flat_size(:binary.copy("a", 64), 10)
    end

    test "bitstring of 513 bits" do
      assert_flat_size(<<0::513>>, 8)
    end

    test "longer binary" do
      assert_flat_size(:binary.copy("a", 1000), 8)
    end

    test "external fun" do
      assert_flat_size(&:lists.map/2, 2)
    end

    test "fun with no free variables" do
      assert_flat_size(fn -> :ok end, 2)
    end

    test "fun with free variables" do
      integer = wrap_term(42)
      list = wrap_term([1])

      assert_flat_size(fn -> {integer, list} end, 6)
    end

    test "local pid" do
      assert_flat_size(self(), 0)
    end

    test "pid of another node" do
      assert_flat_size(remote_pid(), 4)
    end

    test "pid of the client's node name and another creation" do
      assert_flat_size(remote_pid(node()), 4)
    end

    test "local port" do
      assert_flat_size(hd(Port.list()), 0)
    end

    test "port of another node" do
      assert_flat_size(remote_port(), 4)
    end

    test "port of the client's node name and another creation" do
      assert_flat_size(remote_port(node()), 4)
    end

    test "local reference" do
      assert_flat_size(make_ref(), 3)
    end

    test "reference of another node with 1 id" do
      assert_flat_size(remote_ref(1), 4)
    end

    test "reference of another node with 2 ids" do
      assert_flat_size(remote_ref(2), 5)
    end

    test "reference of another node with 3 ids" do
      assert_flat_size(remote_ref(3), 5)
    end

    test "reference of another node with 4 ids" do
      assert_flat_size(remote_ref(4), 6)
    end

    test "reference of another node with 5 ids" do
      assert_flat_size(remote_ref(5), 6)
    end

    test "reference of the client's node name and another creation" do
      assert_flat_size(remote_ref(3, node()), 5)
    end

    # The client-only tests of tries with a known shape and of interpreted funs have no counterpart
    # here.

    # OTP 28 has no native records.
    if String.to_integer(System.otp_release()) >= 29 do
      test "native record" do
        assert_flat_size(:records.create(:nr, :point, [x: 1, y: 2], %{is_exported: true}), 15)
      end

      test "native record with no fields" do
        assert_flat_size(:records.create(:nr, :empty, [], %{is_exported: true}), 8)
      end

      test "native record with a value that takes words" do
        assert_flat_size(:records.create(:nr, :point, [x: 1, y: 1.5], %{is_exported: true}), 17)
      end
    end

    test "counts a term used twice both times" do
      list = wrap_term([1])

      assert_flat_size({list, list}, 7)
    end

    test "terms of many types nested in each other" do
      assert_flat_size([%{a: {1.5, "abc"}}, 2 ** 64], 21)
    end

    test "list of 100,000 elements" do
      assert_flat_size(Enum.to_list(1..100_000), 200_000)
    end

    test "term nested 100,000 levels deep" do
      term = Enum.reduce(1..100_000, 1, fn _i, acc -> {acc} end)

      assert_flat_size(term, 200_000)
    end

    for size <- [239, 254, 256, 4096] do
      test "map of #{size} keys" do
        map = Map.new(1..unquote(size), &{&1, &1})

        assert :erts_debug.flat_size(map) >= map_size_lower_bound(unquote(size))
      end
    end

    test "map of more than 32 keys with values that take words" do
      map = Map.new(1..40, &{&1, &1})
      bigger = %{map | 1 => [1]}
      biggest = %{bigger | 2 => 1.5}

      assert :erts_debug.flat_size(bigger) == :erts_debug.flat_size(map) + 2
      assert :erts_debug.flat_size(biggest) == :erts_debug.flat_size(map) + 4
    end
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

  describe "size/1" do
    # The flat size is there too, since a term that shares nothing has the same size in both.
    defp assert_sizes(term, expected_flat_size, expected_size) do
      wrapped = wrap_term(term)

      assert :erts_debug.flat_size(wrapped) == expected_flat_size
      assert :erts_debug.size(wrapped) == expected_size
    end

    test "atom" do
      assert_sizes(:abc, 0, 0)
    end

    test "small integer" do
      assert_sizes(42, 0, 0)
    end

    test "big integer" do
      assert_sizes(2 ** 64, 3, 3)
    end

    test "float" do
      assert_sizes(1.5, 2, 2)
    end

    test "empty list" do
      assert_sizes([], 0, 0)
    end

    test "list" do
      assert_sizes([1, 2], 4, 4)
    end

    test "improper list" do
      assert_sizes([:a | 1.5], 4, 4)
    end

    test "tuple" do
      assert_sizes({:a, [1]}, 5, 5)
    end

    test "map" do
      assert_sizes(%{b: 2, c: 3}, 8, 8)
    end

    test "map of more than 32 keys" do
      map = Map.new(1..40, &{&1, &1})

      assert :erts_debug.size(map) == :erts_debug.flat_size(map)
    end

    test "binary" do
      assert_sizes("abc", 3, 3)
    end

    test "fun with free variables" do
      integer = wrap_term(42)
      list = wrap_term([1])

      assert_sizes(fn -> {integer, list} end, 6, 6)
    end

    test "pid of another node" do
      assert_sizes(remote_pid(), 4, 4)
    end

    test "list of 100,000 elements" do
      assert_sizes(Enum.to_list(1..100_000), 200_000, 200_000)
    end

    test "the same list in the head and the tail of a list" do
      list = rebuild([:a | :b])

      assert_sizes([list | list], 6, 4)
    end

    test "list and a longer one built on it" do
      tail = rebuild([1, 2])

      assert_sizes({tail, [0 | tail]}, 13, 9)
    end

    test "equal lists built apart" do
      assert_sizes({rebuild([1]), rebuild([1])}, 7, 7)
    end

    test "the same float twice" do
      float = rebuild(1.5)

      assert_sizes({float, float}, 7, 5)
    end

    test "equal floats built apart" do
      assert_sizes({rebuild(1.5), rebuild(1.5)}, 7, 7)
    end

    test "the same big integer in a tuple and in a list" do
      integer = rebuild(2 ** 64)

      assert_sizes({integer, integer, [integer | integer]}, 18, 9)
    end

    # The client-only test of equal big integers built apart has no counterpart here, since the BEAM
    # counts both.

    test "different big integers with the same low 64 bits" do
      assert_sizes({rebuild(2 ** 64), rebuild(2 ** 65)}, 9, 9)
    end

    test "big integer and its negative" do
      assert_sizes({rebuild(2 ** 64), rebuild(-(2 ** 64))}, 9, 9)
    end

    test "the same binary twice" do
      binary = rebuild("abc")

      assert_sizes({binary, binary}, 9, 6)
    end

    test "the same pid of another node twice" do
      pid = remote_pid()

      assert_sizes({pid, pid}, 11, 7)
    end

    test "the same port of another node twice" do
      port = remote_port()

      assert_sizes({port, port}, 11, 7)
    end

    test "the same reference twice" do
      ref = make_ref()

      assert_sizes({ref, ref}, 9, 6)
    end

    test "empty tuples" do
      assert_sizes({rebuild({}), rebuild({})}, 3, 3)
    end

    test "equal external captures built apart" do
      assert_sizes({rebuild(&:lists.map/2), rebuild(&:lists.map/2)}, 7, 5)
    end

    test "captures of functions with different names" do
      assert_sizes({rebuild(&:lists.map/2), rebuild(&:lists.filter/2)}, 7, 7)
    end

    test "captures of functions with different arities" do
      assert_sizes({rebuild(&:lists.seq/2), rebuild(&:lists.seq/3)}, 7, 7)
    end

    test "captures of functions of different modules" do
      assert_sizes({rebuild(&:lists.map/2), rebuild(&:maps.map/2)}, 7, 7)
    end

    test "the same fun twice" do
      list = wrap_term([1])
      fun = fn -> list end

      assert_sizes({fun, fun}, 13, 8)
    end

    test "fun with the same list in two free variables" do
      list = rebuild([1])
      left = wrap_term(list)
      right = wrap_term(list)

      assert_sizes(fn -> {left, right} end, 8, 6)
    end

    test "the same map twice" do
      map = rebuild(%{a: 1})

      assert_sizes({map, map}, 15, 9)
    end

    test "empty maps built apart" do
      assert_sizes({rebuild(%{}), rebuild(%{})}, 9, 9)
    end

    test "maps with the same keys made from one another" do
      map = rebuild(%{~c"atom" => :first, i: 0})

      assert_sizes([map, %{map | ~c"atom" => :other}, %{map | i: 42}], 54, 32)
    end

    test "map of more than 32 keys with the same list in each value" do
      list = rebuild([1])
      map = Map.new(0..39, &{&1, list})

      assert :erts_debug.size(map) == :erts_debug.flat_size(map) - 39 * 2
    end

    test "the same map of more than 32 keys twice" do
      map = Map.new(1..40, &{&1, &1})

      assert :erts_debug.size({map, map}) == :erts_debug.size(map) + 3
    end

    test "maps of more than 32 keys made from one another" do
      map = Map.new(1..40, &{&1, &1})
      map2 = %{map | 1 => :x}
      size = :erts_debug.size({map, map2})

      assert size > :erts_debug.size(map) + 3
      assert size < :erts_debug.size(map) + :erts_debug.size(map2)
    end

    # The client-only tests of tries with a known shape have no counterpart here.

    # OTP 28 has no native records.
    if String.to_integer(System.otp_release()) >= 29 do
      test "the same native record twice" do
        record = :records.create(:nr, :point, [x: 1, y: 2], %{is_exported: true})

        assert_sizes({record, record}, 33, 18)
      end

      test "native record with the same list in two fields" do
        list = rebuild([1])
        record = :records.create(:nr, :point, [x: list, y: list], %{is_exported: true})

        assert_sizes(record, 19, 19)
      end

      test "native record and then a list it holds" do
        list = rebuild([1])
        record = :records.create(:nr, :point, [x: list, y: list], %{is_exported: true})

        assert_sizes({record, list}, 24, 24)
      end

      test "list and then a native record that holds it" do
        list = rebuild([1])
        record = :records.create(:nr, :point, [x: list, y: list], %{is_exported: true})

        assert_sizes({list, record}, 24, 24)
      end
    end

    test "term with the same term twice on each of 1,000 levels" do
      term = Enum.reduce(1..1000, 1, fn _i, acc -> {acc, acc} end)

      assert :erts_debug.size(term) == 3000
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
