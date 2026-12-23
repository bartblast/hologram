defmodule Hologram.ExJsConsistency.Erlang.ErtsInternalTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/erts_internal_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  @missing_program {:spawn_executable, "/nosuch_hologram"}

  defp closed_port, do: port("0.99999")

  defp dead_pid do
    {pid, monitor} = spawn_monitor(fn -> :ok end)
    assert_receive {:DOWN, ^monitor, :process, ^pid, :normal}

    pid
  end

  # A PID of another node
  defp remote_pid(node \\ :a@host, creation \\ 7) do
    name = Atom.to_string(node)

    :erlang.binary_to_term(
      <<131, 88, 119, byte_size(name), name::binary, 5::32, 0::32, creation::32>>
    )
  end

  # A port of another node
  defp remote_port do
    :erlang.binary_to_term(<<131, 120, 119, 6, "a@host", 5::64, 7::32>>)
  end

  # For a process other than the caller, the BEAM returns a reference and sends the answer. The client
  # always returns the answer.
  defp process_flag_answer(pid, flag, value) do
    ref = :erts_internal.process_flag(pid, flag, value)
    assert is_reference(ref)
    assert_receive {^ref, answer}

    answer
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

    test "value past the integer size limit" do
      text = "1" <> String.duplicate("0", 1_048_560)

      assert :erts_internal.binary_to_integer(text, 16) == :big
    end

    test "negative value past the integer size limit" do
      text = "-1" <> String.duplicate("0", 1_048_560)

      assert :erts_internal.binary_to_integer(text, 16) == :big
    end

    test "too many characters in base 10, with an invalid one" do
      text = "-00x" <> String.duplicate("1", 1_262_611)

      assert :erts_internal.binary_to_integer(text, 10) == :big
    end

    test "too many characters in base 2, with an invalid one" do
      text = "x" <> String.duplicate("1", 4_194_304)

      assert :erts_internal.binary_to_integer(text, 2) == :big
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

  describe "garbage_collect/1" do
    test "major" do
      assert :erts_internal.garbage_collect(:major) == true
    end

    test "minor" do
      assert :erts_internal.garbage_collect(:minor) == true
    end

    test "raises ArgumentError if the mode is not valid" do
      for mode <- [:abc, 1] do
        assert_error ArgumentError, "argument error", {:erts_internal, :garbage_collect, [mode]}
      end
    end

    test "error frame carries args and error_info" do
      arg = wrap_term(:abc)

      top_frame =
        try do
          :erts_internal.garbage_collect(arg)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:erts_internal, :garbage_collect, [:abc],
                [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "get_creation/0" do
    test "returns undefined" do
      assert :erts_internal.get_creation() == :undefined
    end
  end

  describe "group_leader/2" do
    # The client-only test has no counterpart here:
    # "returns true for a standard output device"

    # Each test process has a group leader of its own, so no other test sees the change.
    setup do
      [group_leader: Process.group_leader(), other_creation: :erlang.system_info(:creation) + 1]
    end

    test "sets the group leader of the caller" do
      leader = remote_pid()

      assert :erts_internal.group_leader(leader, self()) == true
      assert Process.group_leader() == leader
    end

    test "sets a group leader that has ended or is of another creation of the local node", %{
      other_creation: other_creation
    } do
      for leader <- [dead_pid(), remote_pid(node(), other_creation)] do
        assert :erts_internal.group_leader(leader, self()) == true
        assert Process.group_leader() == leader
      end
    end

    test "does nothing for a process of another node", %{group_leader: group_leader} do
      assert :erts_internal.group_leader(remote_pid(), remote_pid()) == true
      assert Process.group_leader() == group_leader
    end

    test "returns badarg for a process that has ended", %{group_leader: group_leader} do
      assert :erts_internal.group_leader(group_leader, dead_pid()) == :badarg
    end

    test "returns badarg if the group leader is not a PID", %{
      group_leader: group_leader,
      other_creation: other_creation
    } do
      for pid <- [self(), dead_pid(), remote_pid(node(), other_creation), remote_pid()] do
        assert :erts_internal.group_leader(1, pid) == :badarg
      end

      assert Process.group_leader() == group_leader
    end

    test "returns badarg if the second argument is not a PID", %{group_leader: group_leader} do
      for term <- [1, closed_port(), :nosuch_hologram] do
        assert :erts_internal.group_leader(group_leader, term) == :badarg
      end
    end

    test "raises ArgumentError for a PID of the local node from another creation", %{
      group_leader: group_leader,
      other_creation: other_creation
    } do
      assert_error ArgumentError,
                   "argument error",
                   {:erts_internal, :group_leader,
                    [group_leader, remote_pid(node(), other_creation)]}
    end

    # The BEAM can give false here, when the other process has to set it itself.
    test "sets the group leader of another process" do
      pid = spawn_link(fn -> Process.sleep(:infinity) end)
      leader = remote_pid()

      assert :erts_internal.group_leader(leader, pid) in [true, false]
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

    test "value past the integer size limit" do
      charlist = String.to_charlist("1" <> String.duplicate("0", 1_048_560))

      assert :erts_internal.list_to_integer(charlist, 16) == :big
    end

    test "negative value past the integer size limit" do
      charlist = String.to_charlist("-1" <> String.duplicate("0", 1_048_560))

      assert :erts_internal.list_to_integer(charlist, 16) == :big
    end

    test "too many characters in base 10, with an invalid one after 18 digits" do
      charlist =
        String.to_charlist("-00" <> String.duplicate("1", 18) <> String.duplicate("x", 1_262_594))

      assert :erts_internal.list_to_integer(charlist, 10) == :big
    end

    test "too many characters in base 2, with an invalid one after 60 digits" do
      charlist = String.to_charlist(String.duplicate("1", 60) <> String.duplicate("x", 4_194_245))

      assert :erts_internal.list_to_integer(charlist, 2) == :big
    end

    test "too many characters, with an invalid one after 17 digits" do
      charlist = String.to_charlist(String.duplicate("1", 17) <> String.duplicate("x", 1_262_595))
      {integer, rest} = :erts_internal.list_to_integer(charlist, 10)

      assert integer == 11_111_111_111_111_111
      assert length(rest) == 1_262_595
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

  describe "open_port/2" do
    # A valid {:spawn, _} or {:fd, _, _} opens a port on the BEAM, so only the JavaScript tests have those.

    test "no options" do
      opts = []

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "options not a list" do
      opts = :binary

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "improper list of options" do
      opts = [:binary | :eof]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "all the options without a value that fit together" do
      opts = [
        :stream,
        :binary,
        :eof,
        :exit_status,
        :hide,
        :in,
        :out,
        :overlapped_io,
        :use_stdio,
        :stderr_to_stdout,
        :line
      ]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "unknown option" do
      opts = [:binary, :x]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "option that is neither an atom nor a tuple" do
      opts = [1]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "unknown option with a value" do
      opts = [x: 1]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "option with a value that takes none" do
      opts = [exit_status: true]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "option tuple with one element" do
      opts = [{:packet}]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "option tuple with three elements" do
      opts = [{:packet, 1, 2}]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "empty option tuple" do
      opts = [{}]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "option with a name that is not an atom" do
      opts = [{"packet", 1}]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "packet option, 1" do
      opts = [packet: 1]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "packet option, 2" do
      opts = [packet: 2]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "packet option, 4" do
      opts = [packet: 4]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "packet option, size that is not supported" do
      opts = [packet: 3]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "packet option, only the low 32 bits count" do
      opts = [packet: 4_294_967_297]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "packet option, low 32 bits of a negative size" do
      opts = [packet: -4_294_967_295]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "packet option, integer too large to be read" do
      opts = [packet: 576_460_752_303_423_489]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "packet option, float" do
      opts = [packet: 1.0]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "line option, smallest length" do
      opts = [line: 1]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "line option, zero" do
      opts = [line: 0]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "line option, largest length" do
      opts = [line: 576_460_752_303_423_487]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "line option, too large length" do
      opts = [line: 576_460_752_303_423_488]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "line option, not an integer" do
      opts = [line: :x]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "line and packet options" do
      opts = [:line, packet: 1]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "line with a length and packet options" do
      opts = [packet: 1, line: 1]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "stream option after the line and packet ones" do
      opts = [:line, {:packet, 1}, :stream]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "stream option before the line and packet ones" do
      opts = [:stream, :line, packet: 1]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "nouse_stdio option" do
      opts = [:nouse_stdio]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "stderr_to_stdout and nouse_stdio options" do
      opts = [:stderr_to_stdout, :nouse_stdio]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "stderr_to_stdout option with use_stdio after nouse_stdio" do
      opts = [:stderr_to_stdout, :nouse_stdio, :use_stdio]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "env option, no variables" do
      opts = [env: []]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "env option, variables to set and unset" do
      opts = [env: [{~c"A", ~c"b=c"}, {~c"B", false}, {~c"C", []}]]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "env option, nested name and value" do
      opts = [env: [{[~c"A", ~c"B"], [~c"b"]}]]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "env option, name with an equals sign" do
      opts = [env: [{~c"A=B", ~c"b"}]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "env option, invalid name of a variable to unset" do
      opts = [env: [{~c"A=B", false}]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "env option, binary name" do
      opts = [env: [{"A", ~c"b"}]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "env option, binary value" do
      opts = [env: [{~c"A", "b"}]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "env option, value with a null character" do
      opts = [env: [{~c"A", [0]}]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "env option, true as a value" do
      opts = [env: [{~c"A", true}]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "env option, variable with three elements" do
      opts = [env: [{~c"A", ~c"b", 1}]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "env option, variable that is not a tuple" do
      opts = [env: [~c"A"]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "env option, improper list" do
      opts = [env: [{~c"A", ~c"b"} | :x]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "env option, not a list" do
      opts = [env: :x]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "args option, no arguments" do
      opts = [args: []]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "args option, binary, atom and list arguments" do
      opts = [args: ["a", "", :b, ~c"c", [], [~c"d", [[101]]]]]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "args option, largest code point of two bytes in UTF-16" do
      opts = [args: [[65_535]]]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "args option, binary that is not UTF-8" do
      opts = [args: [<<255>>]]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "args option, bitstring argument" do
      opts = [args: [<<1::3>>]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    # OTP 28 accepts a null character in a binary.
    if String.to_integer(System.otp_release()) >= 29 do
      test "args option, binary with a null character" do
        opts = [args: ["a\0"]]

        assert :erts_internal.open_port(@missing_program, opts) == :badopt
      end
    end

    test "args option, atom with a null character" do
      opts = [args: [:"a\0"]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "args option, list with a null character" do
      opts = [args: [[97, 0]]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    # A Windows BEAM accepts surrogates.
    @tag :skip_on_windows
    test "args option, surrogate" do
      opts = [args: [[55_296]]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "args option, too large code point" do
      opts = [args: [[1_114_112]]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "args option, negative code point" do
      opts = [args: [[-1]]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "args option, integer outside the safe range" do
      opts = [args: [[1_180_591_620_717_411_303_424]]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "args option, float in a list" do
      opts = [args: [[1.0]]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "args option, atom in a list" do
      opts = [args: [[:a]]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "args option, binary in a list" do
      opts = [args: [["a"]]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "args option, improper list argument" do
      opts = [args: [[97 | 98]]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "args option, integer argument" do
      opts = [args: [1]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "args option, improper list" do
      opts = [args: ["a" | "b"]]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "args option, not a list" do
      opts = [args: "a"]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "arg0 option" do
      opts = [arg0: "a"]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "arg0 option, empty list" do
      opts = [arg0: []]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "arg0 option, invalid name" do
      opts = [arg0: 1]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "cd option" do
      opts = [cd: "/nosuch_hologram"]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "cd option, empty list" do
      opts = [cd: []]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "cd option, invalid name" do
      opts = [cd: 1]

      assert :erts_internal.open_port(@missing_program, opts) == :badarg
    end

    test "cd option, only the last one counts" do
      opts = [cd: 1, cd: "a"]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "cd option, last one invalid" do
      opts = [cd: "a", cd: 1]

      assert :erts_internal.open_port(@missing_program, opts) == :badarg
    end

    test "cd option, invalid name before an unknown option" do
      opts = [cd: 1, x: 1]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "parallelism option, true" do
      opts = [parallelism: true]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "parallelism option, false" do
      opts = [parallelism: false]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "parallelism option, not a boolean" do
      opts = [parallelism: 1]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "busy_limits_port option, disabled" do
      opts = [busy_limits_port: :disabled]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "busy_limits_port option, low and high limit" do
      opts = [busy_limits_port: {1, 18_446_744_073_709_551_614}]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "busy_limits_port option, low limit above the high one" do
      opts = [busy_limits_port: {2, 1}]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "busy_limits_port option, zero" do
      opts = [busy_limits_port: {0, 1}]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "busy_limits_port option, too large limit" do
      opts = [busy_limits_port: {1, 18_446_744_073_709_551_615}]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "busy_limits_port option, float" do
      opts = [busy_limits_port: {1.0, 2}]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "busy_limits_port option, three limits" do
      opts = [busy_limits_port: {1, 2, 3}]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "busy_limits_port option, unknown atom" do
      opts = [busy_limits_port: :x]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "busy_limits_msgq option, disabled" do
      opts = [busy_limits_msgq: :disabled]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "busy_limits_msgq option, low and high limit" do
      opts = [busy_limits_msgq: {1, 18_446_744_073_709_551_614}]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "busy_limits_msgq option, low limit above the high one" do
      opts = [busy_limits_msgq: {2, 1}]

      assert :erts_internal.open_port(@missing_program, opts) == :enoent
    end

    test "busy_limits_msgq option, zero" do
      opts = [busy_limits_msgq: {0, 1}]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "busy_limits_msgq option, too large limit" do
      opts = [busy_limits_msgq: {1, 18_446_744_073_709_551_615}]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "busy_limits_msgq option, float" do
      opts = [busy_limits_msgq: {1.0, 2}]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "busy_limits_msgq option, three limits" do
      opts = [busy_limits_msgq: {1, 2, 3}]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "busy_limits_msgq option, unknown atom" do
      opts = [busy_limits_msgq: :x]

      assert :erts_internal.open_port(@missing_program, opts) == :badopt
    end

    test "options checked before the name" do
      assert :erts_internal.open_port(:x, [:x]) == :badopt
    end

    test "name not a tuple" do
      assert :erts_internal.open_port(:x, []) == :badarg
    end

    test "empty tuple name" do
      assert :erts_internal.open_port({}, []) == :badarg
    end

    test "unknown kind of name" do
      assert :erts_internal.open_port({:x, "a"}, []) == :badarg
    end

    test "kind of name that is not an atom" do
      assert :erts_internal.open_port({"spawn", "a"}, []) == :badarg
    end

    test "spawn_executable, atom name" do
      assert :erts_internal.open_port({:spawn_executable, :nosuch_hologram}, []) == :enoent
    end

    test "spawn_executable, nested list name" do
      assert :erts_internal.open_port({:spawn_executable, [~c"/nosuch", [95, ~c"hologram"]]}, []) ==
               :enoent
    end

    # Windows looks an empty name up as a path, with a result that is not reliable.
    @tag :skip_on_windows
    test "spawn_executable, empty binary name" do
      assert :erts_internal.open_port({:spawn_executable, ""}, []) == :enoent
    end

    @tag :skip_on_windows
    test "spawn_executable, empty atom name" do
      assert :erts_internal.open_port({:spawn_executable, :""}, []) == :enoent
    end

    @tag :skip_on_windows
    test "spawn_executable, empty list in a list name" do
      assert :erts_internal.open_port({:spawn_executable, [[]]}, []) == :enoent
    end

    test "spawn_executable, empty list name" do
      assert :erts_internal.open_port({:spawn_executable, []}, []) == :badarg
    end

    # OTP 28 accepts a null character in a binary.
    if String.to_integer(System.otp_release()) >= 29 do
      test "spawn_executable, name with a null character" do
        assert :erts_internal.open_port({:spawn_executable, "a\0"}, []) == :badarg
      end
    end

    test "spawn_executable, integer name" do
      assert :erts_internal.open_port({:spawn_executable, 1}, []) == :badarg
    end

    test "spawn_executable, no name" do
      assert :erts_internal.open_port({:spawn_executable}, []) == :badarg
    end

    test "spawn_executable, three elements" do
      assert :erts_internal.open_port({:spawn_executable, "a", 1}, []) == :badarg
    end

    test "spawn_driver, unknown driver" do
      assert :erts_internal.open_port({:spawn_driver, "nosuch_hologram"}, []) == :badarg
    end

    test "spawn, empty list name" do
      assert :erts_internal.open_port({:spawn, []}, []) == :badarg
    end

    test "spawn, integer name" do
      assert :erts_internal.open_port({:spawn, 1}, []) == :badarg
    end

    test "spawn, args option" do
      assert :erts_internal.open_port({:spawn, "nosuch_hologram"}, args: []) == :badarg
    end

    test "spawn, arg0 option" do
      assert :erts_internal.open_port({:spawn, "nosuch_hologram"}, arg0: "a") == :badarg
    end

    test "spawn, invalid directory" do
      assert :erts_internal.open_port({:spawn, "nosuch_hologram"}, cd: 1) == :badarg
    end

    test "fd, one descriptor" do
      assert :erts_internal.open_port({:fd, 0}, []) == :badarg
    end

    test "fd, three descriptors" do
      assert :erts_internal.open_port({:fd, 0, 1, 2}, []) == :badarg
    end

    test "fd, descriptor that is not an integer" do
      assert :erts_internal.open_port({:fd, 0, :x}, []) == :badarg
    end

    test "fd, too large descriptor" do
      assert :erts_internal.open_port({:fd, 576_460_752_303_423_488, 1}, []) == :badarg
    end

    test "fd, too small descriptor" do
      assert :erts_internal.open_port({:fd, 0, -576_460_752_303_423_489}, []) == :badarg
    end

    test "fd, exit_status option" do
      assert :erts_internal.open_port({:fd, 0, 1}, [:exit_status]) == :badarg
    end

    test "fd, args option" do
      assert :erts_internal.open_port({:fd, 0, 1}, args: []) == :badarg
    end

    test "fd, invalid directory" do
      assert :erts_internal.open_port({:fd, 0, 1}, cd: 1) == :badarg
    end

    test "list name nested deeper than the JS stack allows" do
      deep_name = Enum.reduce(1..100_000, ~c"a", fn _i, acc -> [acc] end)

      assert :erts_internal.open_port({:spawn_executable, deep_name}, []) == :enoent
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

  describe "process_flag/3" do
    test "sets save_calls of the caller and gives its old value" do
      assert :erts_internal.process_flag(self(), :save_calls, 5) == 0
      assert :erts_internal.process_flag(self(), :save_calls, 10_000) == 5
      assert :erts_internal.process_flag(self(), :save_calls, 0) == 10_000
      assert :erts_internal.process_flag(self(), :save_calls, 0) == 0
    end

    test "sets save_calls of another process" do
      pid = spawn_link(fn -> Process.sleep(:infinity) end)

      assert process_flag_answer(pid, :save_calls, 5) == 0
      assert process_flag_answer(pid, :save_calls, 6) == 5
      assert process_flag_answer(pid, :save_calls, 0) == 6
      assert :erts_internal.process_flag(self(), :save_calls, 0) == 0
    end

    test "another flag" do
      assert :erts_internal.process_flag(self(), :priority, :high) == :badarg
    end

    test "flag that is not an atom" do
      assert :erts_internal.process_flag(self(), 1, 1) == :badarg
    end

    test "bad value" do
      assert :erts_internal.process_flag(self(), :save_calls, -1) == :badarg
      assert :erts_internal.process_flag(self(), :save_calls, 10_001) == :badarg
      assert :erts_internal.process_flag(self(), :save_calls, 1.0) == :badarg
    end

    test "process that has ended" do
      assert :erts_internal.process_flag(dead_pid(), :save_calls, 1) == :badtype
    end

    test "process of another node" do
      assert :erts_internal.process_flag(remote_pid(), :save_calls, 1) == :badtype
    end

    test "process of the client's node from another creation" do
      pid = remote_pid(node(), :erlang.system_info(:creation) + 1)

      assert :erts_internal.process_flag(pid, :save_calls, 1) == :badtype
    end

    test "not a PID" do
      assert :erts_internal.process_flag(:a, :save_calls, 1) == :badtype
    end

    test "process that has ended, with a bad flag and value" do
      assert :erts_internal.process_flag(dead_pid(), :priority, -1) == :badtype
    end
  end

  describe "time_unit/0" do
    test "returns nanoseconds" do
      assert :erts_internal.time_unit() == 1_000_000_000
    end
  end
end
