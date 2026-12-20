defmodule Hologram.ExJsConsistency.Erlang.ErtsInternalTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/erts_internal_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  defp closed_port, do: port("0.99999")

  # A port of another node
  defp remote_port do
    :erlang.binary_to_term(<<131, 120, 119, 6, "a@host", 5::64, 7::32>>)
  end

  describe "binary_to_integer/2" do
    test "base 10" do
      assert :erts_internal.binary_to_integer("123", 10) == 123
    end

    test "base 2" do
      assert :erts_internal.binary_to_integer("101", 2) == 5
    end

    test "base 8" do
      assert :erts_internal.binary_to_integer("17", 8) == 15
    end

    test "base 16 lower case" do
      assert :erts_internal.binary_to_integer("ff", 16) == 255
    end

    test "base 16 upper case" do
      assert :erts_internal.binary_to_integer("FF", 16) == 255
    end

    test "base 36 mixed case" do
      assert :erts_internal.binary_to_integer("zZ", 36) == 1295
    end

    test "odd base" do
      assert :erts_internal.binary_to_integer("212", 3) == 23
    end

    test "leading plus sign" do
      assert :erts_internal.binary_to_integer("+12", 10) == 12
    end

    test "leading minus sign" do
      assert :erts_internal.binary_to_integer("-12", 10) == -12
    end

    test "negative zero" do
      assert :erts_internal.binary_to_integer("-0", 10) == 0
    end

    test "leading zeros" do
      assert :erts_internal.binary_to_integer("007", 10) == 7
    end

    test "invalid digit for the base" do
      assert :erts_internal.binary_to_integer("12a", 10) == :badarg
    end

    test "empty binary" do
      assert :erts_internal.binary_to_integer("", 10) == :badarg
    end

    test "sign without digits" do
      assert :erts_internal.binary_to_integer("+", 10) == :badarg
    end

    test "space" do
      assert :erts_internal.binary_to_integer(" 1", 10) == :badarg
    end

    test "underscore" do
      assert :erts_internal.binary_to_integer("1_0", 10) == :badarg
    end

    test "0x prefix in base 16" do
      assert :erts_internal.binary_to_integer("0x1", 16) == :badarg
    end

    test "non-ASCII character" do
      assert :erts_internal.binary_to_integer("é", 10) == :badarg
    end

    test "invalid UTF-8 byte" do
      assert :erts_internal.binary_to_integer(<<255>>, 36) == :badarg
    end

    test "not a binary" do
      assert :erts_internal.binary_to_integer(:a, 10) == :badarg
    end

    test "non-byte bitstring" do
      assert :erts_internal.binary_to_integer(<<1::4>>, 10) == :badarg
    end

    test "base 1" do
      assert :erts_internal.binary_to_integer("1", 1) == :badarg
    end

    test "base 37" do
      assert :erts_internal.binary_to_integer("1", 37) == :badarg
    end

    test "float base" do
      assert :erts_internal.binary_to_integer("1", 2.0) == :badarg
    end
  end

  describe "cmp_term/2" do
    test "equal terms" do
      assert :erts_internal.cmp_term({1, [:a]}, {1, [:a]}) == 0
    end

    test "integer before a float, even a smaller one" do
      assert :erts_internal.cmp_term(2, 1.0) == -1
    end

    test "float after an integer, even a bigger one" do
      assert :erts_internal.cmp_term(1.0, 2) == 1
    end

    test "floats by value" do
      assert :erts_internal.cmp_term(1.5, 2.5) == -1
    end

    test "-0.0 before 0.0" do
      assert :erts_internal.cmp_term(-0.0, 0.0) == -1
    end

    test "list items exactly" do
      assert :erts_internal.cmp_term([1], [1.0]) == -1
    end

    test "tuple items exactly" do
      assert :erts_internal.cmp_term({1.0}, {1}) == 1
    end

    test "map values exactly" do
      assert :erts_internal.cmp_term(%{a: 1}, %{a: 1.0}) == -1
    end

    test "map keys exactly" do
      assert :erts_internal.cmp_term(%{1 => :a}, %{1.0 => :a}) == -1
    end

    test "number before atom" do
      assert :erts_internal.cmp_term(:a, 1) == 1
    end

    test "atom before tuple" do
      assert :erts_internal.cmp_term(:a, {:a}) == -1
    end

    test "tuple before map" do
      assert :erts_internal.cmp_term(%{}, {:a}) == 1
    end

    test "map before list" do
      assert :erts_internal.cmp_term(%{}, [:a]) == -1
    end

    test "list before bitstring" do
      assert :erts_internal.cmp_term(~c"a", "a") == -1
    end
  end

  describe "create_dist_channel/3" do
    test "plausible args" do
      assert :erts_internal.create_dist_channel(:a@host, self(), {0, 1}) == :badarg
    end

    test "args of wrong types" do
      assert :erts_internal.create_dist_channel(1, 2, 3) == :badarg
    end
  end

  describe "get_creation/0" do
    test "returns undefined" do
      assert :erts_internal.get_creation() == :undefined
    end
  end

  describe "list_to_integer/2" do
    test "whole string" do
      assert :erts_internal.list_to_integer(~c"123", 10) == {123, []}
    end

    test "rest after the digits" do
      assert :erts_internal.list_to_integer(~c"12a", 10) == {12, ~c"a"}
    end

    test "leading plus sign and rest" do
      assert :erts_internal.list_to_integer(~c"+12 x", 10) == {12, ~c" x"}
    end

    test "base 16 mixed case" do
      assert :erts_internal.list_to_integer(~c"aF", 16) == {175, []}
    end

    test "base 36 mixed case" do
      assert :erts_internal.list_to_integer(~c"Zz", 36) == {1295, []}
    end

    test "negative zero" do
      assert :erts_internal.list_to_integer(~c"-0", 10) == {0, []}
    end

    test "improper tail after the last digit" do
      assert :erts_internal.list_to_integer([?1 | ?2], 10) == {1, ?2}
    end

    test "improper tail after every head" do
      assert :erts_internal.list_to_integer([?1, ?2 | :t], 10) == {12, :t}
    end

    test "non-integer element" do
      assert :erts_internal.list_to_integer([?1, :x], 10) == {1, [:x]}
    end

    test "empty list" do
      assert :erts_internal.list_to_integer([], 10) == :no_integer
    end

    test "sign without digits" do
      assert :erts_internal.list_to_integer(~c"-", 10) == :no_integer
    end

    test "space" do
      assert :erts_internal.list_to_integer(~c" 1", 10) == :no_integer
    end

    test "sign before an improper tail" do
      assert :erts_internal.list_to_integer([?- | ?2], 10) == :no_integer
    end

    test "not a list" do
      assert :erts_internal.list_to_integer(:a, 10) == :not_a_list
    end

    test "base 1" do
      assert :erts_internal.list_to_integer([:a], 1) == :badarg
    end

    test "base 1 with an empty list" do
      assert :erts_internal.list_to_integer([], 1) == :no_integer
    end

    test "base 1 with a non-list" do
      assert :erts_internal.list_to_integer(:a, 1) == :not_a_list
    end

    test "base 37" do
      assert :erts_internal.list_to_integer(~c"1", 37) == :badarg
    end

    test "float base" do
      assert :erts_internal.list_to_integer(~c"1", 2.0) == :badarg
    end
  end

  describe "map_next/3" do
    setup do
      [map: %{1 => :a, 2 => :b, 3 => :c}]
    end

    test "error frame carries args and error_info" do
      map = wrap_term(:a)

      top_frame =
        try do
          :erts_internal.map_next(0, map, :iterator)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erts_internal, :map_next, [0, :a, :iterator],
                [error_info: %{module: :erl_erts_errors}]}
    end

    test "path 0 in iterator mode returns every entry", %{map: map} do
      assert :erts_internal.map_next(0, map, :iterator) == {1, :a, {2, :b, {3, :c, :none}}}
    end

    test "a path in the middle returns every entry", %{map: map} do
      assert :erts_internal.map_next(2, map, :iterator) == {1, :a, {2, :b, {3, :c, :none}}}
    end

    test "a path equal to the map size returns every entry", %{map: map} do
      assert :erts_internal.map_next(3, map, :iterator) == {1, :a, {2, :b, {3, :c, :none}}}
    end

    test "path 0 in list mode with an empty acc", %{map: map} do
      assert :erts_internal.map_next(0, map, []) == [{1, :a}, {2, :b}, {3, :c}]
    end

    test "list mode with an improper acc", %{map: map} do
      assert :erts_internal.map_next(0, map, [:x | :y]) == [{1, :a}, {2, :b}, {3, :c}, :x | :y]
    end

    test "list mode with a nonempty acc", %{map: map} do
      assert :erts_internal.map_next(0, map, [:z]) == [{1, :a}, {2, :b}, {3, :c}, :z]
    end

    test "empty map, path 0 in iterator mode" do
      assert :erts_internal.map_next(0, %{}, :iterator) == :none
    end

    test "empty map, path 0 in list mode returns the acc" do
      assert :erts_internal.map_next(0, %{}, [:z]) == [:z]
    end

    test "key path in order, with a duplicate", %{map: map} do
      assert :erts_internal.map_next([3, 1, 3], map, :iterator) ==
               {3, :c, {1, :a, {3, :c, :none}}}
    end

    test "empty key path", %{map: map} do
      assert :erts_internal.map_next([], map, :iterator) == :none
    end

    test "key path over a map of more than 32 keys" do
      keys = Enum.to_list(1..40)
      map = Map.new(keys, &{&1, &1})
      expected = List.foldr(keys, :none, &{&1, &1, &2})

      assert :erts_internal.map_next(keys, map, :iterator) == expected
    end

    test "raises ArgumentError if the map is not a map" do
      assert_error ArgumentError,
                   "argument error",
                   {:erts_internal, :map_next, [0, :foo, :iterator]}
    end

    test "raises ArgumentError if the acc is neither iterator nor a list", %{map: map} do
      assert_error ArgumentError, "argument error", {:erts_internal, :map_next, [0, map, %{}]}
    end

    test "raises ArgumentError if the acc is an atom other than iterator", %{map: map} do
      assert_error ArgumentError, "argument error", {:erts_internal, :map_next, [0, map, :foo]}
    end

    test "raises ArgumentError if the path is negative", %{map: map} do
      assert_error ArgumentError,
                   "argument error",
                   {:erts_internal, :map_next, [-1, map, :iterator]}
    end

    test "raises ArgumentError if the path is greater than the map size", %{map: map} do
      assert_error ArgumentError,
                   "argument error",
                   {:erts_internal, :map_next, [4, map, :iterator]}
    end

    test "raises ArgumentError if the path is 1 for an empty map" do
      assert_error ArgumentError,
                   "argument error",
                   {:erts_internal, :map_next, [1, %{}, :iterator]}
    end

    test "raises ArgumentError if the path is a float", %{map: map} do
      assert_error ArgumentError,
                   "argument error",
                   {:erts_internal, :map_next, [1.0, map, :iterator]}
    end

    test "raises ArgumentError if the path is an atom", %{map: map} do
      assert_error ArgumentError,
                   "argument error",
                   {:erts_internal, :map_next, [:a, map, :iterator]}
    end

    test "raises ArgumentError if the key path is an improper list", %{map: map} do
      assert_error ArgumentError,
                   "argument error",
                   {:erts_internal, :map_next, [[1 | 2], map, :iterator]}
    end

    test "raises ArgumentError if a key in the path is not in the map", %{map: map} do
      assert_error ArgumentError,
                   "argument error",
                   {:erts_internal, :map_next, [[1, 4], map, :iterator]}
    end

    test "raises ArgumentError if a key path is given in list mode", %{map: map} do
      assert_error ArgumentError, "argument error", {:erts_internal, :map_next, [[1], map, []]}
    end
  end

  describe "perf_counter_unit/0" do
    test "returns nanoseconds" do
      assert :erts_internal.perf_counter_unit() == 1_000_000_000
    end
  end

  describe "port_call/3" do
    test "closed local port" do
      assert :erts_internal.port_call(closed_port(), 0, "x") == :badarg
    end

    test "remote port" do
      assert :erts_internal.port_call(remote_port(), 0, "x") == :badarg
    end

    test "atom that names no port" do
      assert :erts_internal.port_call(:nosuch_hologram, 0, "x") == :badarg
    end

    test "not a port" do
      assert :erts_internal.port_call(1, 0, "x") == :badarg
    end
  end

  describe "port_close/1" do
    test "closed local port" do
      assert :erts_internal.port_close(closed_port()) == :badarg
    end

    test "remote port" do
      assert :erts_internal.port_close(remote_port()) == :badarg
    end

    test "atom that names no port" do
      assert :erts_internal.port_close(:nosuch_hologram) == :badarg
    end

    test "not a port" do
      assert :erts_internal.port_close(1) == :badarg
    end
  end

  describe "port_command/3" do
    test "closed local port" do
      assert :erts_internal.port_command(closed_port(), "x", []) == :badarg
    end

    test "remote port" do
      assert :erts_internal.port_command(remote_port(), "x", []) == :badarg
    end

    test "atom that names no port" do
      assert :erts_internal.port_command(:nosuch_hologram, "x", []) == :badarg
    end

    test "not a port" do
      assert :erts_internal.port_command(1, "x", []) == :badarg
    end

    test "both options" do
      assert :erts_internal.port_command(closed_port(), "x", [:force, :nosuspend]) == :badarg
    end

    test "unknown option" do
      assert :erts_internal.port_command(closed_port(), "x", [:force, :x]) == :badopt
    end

    test "non-atom option" do
      assert :erts_internal.port_command(closed_port(), "x", ["force"]) == :badopt
    end

    test "improper list of options" do
      assert :erts_internal.port_command(closed_port(), "x", [:force | :nosuspend]) == :badopt
    end

    test "options not a list" do
      assert :erts_internal.port_command(closed_port(), "x", :force) == :badopt
    end

    test "unknown option and not a port" do
      assert :erts_internal.port_command(1, "x", [:x]) == :badopt
    end
  end

  describe "port_connect/2" do
    test "closed local port" do
      assert :erts_internal.port_connect(closed_port(), self()) == :badarg
    end

    test "remote port" do
      assert :erts_internal.port_connect(remote_port(), self()) == :badarg
    end

    test "atom that names no port" do
      assert :erts_internal.port_connect(:nosuch_hologram, self()) == :badarg
    end

    test "not a port" do
      assert :erts_internal.port_connect(1, self()) == :badarg
    end
  end

  describe "port_control/3" do
    test "closed local port" do
      assert :erts_internal.port_control(closed_port(), 0, "x") == :badarg
    end

    test "remote port" do
      assert :erts_internal.port_control(remote_port(), 0, "x") == :badarg
    end

    test "atom that names no port" do
      assert :erts_internal.port_control(:nosuch_hologram, 0, "x") == :badarg
    end

    test "not a port" do
      assert :erts_internal.port_control(1, 0, "x") == :badarg
    end
  end

  describe "port_info/1" do
    test "closed local port" do
      assert :erts_internal.port_info(closed_port()) == :undefined
    end

    test "remote port" do
      assert :erts_internal.port_info(remote_port()) == :badarg
    end

    test "atom that names no port" do
      assert :erts_internal.port_info(:nosuch_hologram) == :undefined
    end

    test "not a port" do
      assert :erts_internal.port_info(1) == :badarg
    end
  end

  describe "port_info/2" do
    test "closed local port" do
      assert :erts_internal.port_info(closed_port(), :id) == :undefined
    end

    test "remote port" do
      assert :erts_internal.port_info(remote_port(), :id) == :badtype
    end

    test "atom that names no port" do
      assert :erts_internal.port_info(:nosuch_hologram, :id) == :undefined
    end

    test "not a port" do
      assert :erts_internal.port_info(1, :id) == :badtype
    end

    test "unknown item, closed local port" do
      assert :erts_internal.port_info(closed_port(), :x) == :undefined
    end

    test "unknown item, not a port" do
      assert :erts_internal.port_info(1, :x) == :badtype
    end
  end

  describe "time_unit/0" do
    test "returns nanoseconds" do
      assert :erts_internal.time_unit() == 1_000_000_000
    end
  end
end
