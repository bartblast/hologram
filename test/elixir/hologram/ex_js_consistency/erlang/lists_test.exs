defmodule Hologram.ExJsConsistency.Erlang.ListsTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/lists_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  # The depth the tests of deeply nested terms use, the same as in the JavaScript tests.
  @deep_nesting 50_000

  # Flattens to an integer 1 for each level, the leaf, then an integer 2 for each level.
  defp deep_char_data(leaf) do
    Enum.reduce(1..@deep_nesting, leaf, fn _index, char_data -> [1, char_data, 2] end)
  end

  describe "filter/2" do
    setup do
      [fun: fn elem -> elem > 1 end]
    end

    test "empty list", %{fun: fun} do
      assert :lists.filter(fun, []) == []
    end

    test "non-empty list", %{fun: fun} do
      assert :lists.filter(fun, [1, 2, 3]) == [2, 3]
    end

    test "first arg is not an anonymous function" do
      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":lists.filter/2", [:abc, [1, 2, 3]]),
                   fn ->
                     :lists.filter(:abc, [1, 2, 3])
                   end
    end

    # Client error message is intentionally different than server error message.
    test "first arg is an anonymous function with arity different than 1" do
      expected_msg = ~r"""
      no function clause matching in :lists\.filter/2

      The following arguments were given to :lists\.filter/2:

          # 1
          #Function<[0-9]+\.[0-9]+/2 in Hologram\.ExJsConsistency\.Erlang\.ListsTest\."test filter/2 first arg is an anonymous function with arity different than 1"/1>

          # 2
          \[1, 2, 3\]
      """s

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.filter(fn x, y -> x + y > 0 end, [1, 2, 3])
      end
    end

    test "second arg is not a list", %{fun: fun} do
      assert_error ErlangError, build_erlang_error_msg("{:bad_generator, :abc}"), fn ->
        :lists.filter(fun, :abc)
      end
    end

    test "second arg is not a proper list", %{fun: fun} do
      assert_error ErlangError, build_erlang_error_msg("{:bad_generator, 3}"), fn ->
        :lists.filter(fun, [1, 2 | 3])
      end
    end

    test "filter fun doesn't return a boolean" do
      assert_error ErlangError, build_erlang_error_msg("{:bad_filter, 4}"), fn ->
        :lists.filter(fn elem -> 2 * elem end, [2, 3, 4])
      end
    end

    test "error frame carries args" do
      fun = wrap_term(:abc)

      top_frame =
        try do
          :lists.filter(fun, [1])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside lists.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:lists, :filter, [:abc, [1]], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end
  end

  describe "flatmap/2" do
    setup do
      [fun: fn x -> [x, x * 10] end]
    end

    test "returns empty list when given empty list", %{fun: fun} do
      assert :lists.flatmap(fun, []) == []
    end

    test "works with single element list", %{fun: fun} do
      assert :lists.flatmap(fun, [1]) == [1, 10]
    end

    test "works with multiple element list", %{fun: fun} do
      assert :lists.flatmap(fun, [1, 2, 3]) == [1, 10, 2, 20, 3, 30]
    end

    test "returns empty list when mapper returns empty lists" do
      assert :lists.flatmap(fn _x -> [] end, [1, 2, 3]) == []
    end

    test "flattens only one level" do
      assert :lists.flatmap(fn x -> [[[x]]] end, [1, 2]) == [[[1]], [[2]]]
    end

    test "raises FunctionClauseError if the first argument is not an anonymous function" do
      expected_msg = build_function_clause_error_msg(":lists.flatmap/2", [:abc, []])

      assert_error FunctionClauseError, expected_msg, fn -> :lists.flatmap(:abc, []) end
    end

    test "raises FunctionClauseError if the first argument is an anonymous function with arity different than 1" do
      expected_msg = ~r"""
      no function clause matching in :lists\.flatmap/2

      The following arguments were given to :lists\.flatmap/2:

          # 1
          #Function<[0-9]+\.[0-9]+/2 in Hologram\.ExJsConsistency\.Erlang\.ListsTest\."test flatmap/2 raises FunctionClauseError if the first argument is an anonymous function with arity different than 1"/1>

          # 2
          \[\]
      """s

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.flatmap(fn x, y -> x + y end, [])
      end
    end

    test "raises FunctionClauseError if the second argument is not a list", %{fun: fun} do
      expected_msg = ~r"""
      no function clause matching in :lists\.flatmap_1/2

      The following arguments were given to :lists\.flatmap_1/2:

          # 1
          #Function<[0-9]+\.[0-9]+/1 in Hologram\.ExJsConsistency\.Erlang\.ListsTest\.__ex_unit_setup_[0-9]+_0/1>

          # 2
          :abc
      """s

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.flatmap(fun, :abc)
      end
    end

    test "raises FunctionClauseError if the second argument is an improper list", %{fun: fun} do
      expected_msg = build_function_clause_error_msg(":lists.flatmap_1/2", [fun, 3])

      assert_error FunctionClauseError, expected_msg, fn -> :lists.flatmap(fun, [1, 2 | 3]) end
    end

    test "raises ArgumentError if the mapper does not return a proper list" do
      assert_error ArgumentError, "argument error", fn ->
        :lists.flatmap(fn x -> x * 10 end, [1, 2, 3])
      end
    end

    test "error frame carries args" do
      fun = wrap_term(:abc)

      top_frame =
        try do
          :lists.flatmap(fun, [1])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside lists.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:lists, :flatmap, [:abc, [1]], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end

    test "error frame carries args for a non-list second argument", %{fun: fun} do
      list = wrap_term(:abc)

      top_frame =
        try do
          :lists.flatmap(fun, list)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside lists.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:lists, :flatmap_1, [^fun, :abc], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end

    test "error frame carries the improper tail in args", %{fun: fun} do
      list = wrap_term([1, 2 | 3])

      top_frame =
        try do
          :lists.flatmap(fun, list)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside lists.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:lists, :flatmap_1, [^fun, 3], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end

    test "error frame carries the concat operands and error_info for a bad mapper result" do
      fun = wrap_term(fn _x -> :abc end)

      top_frame =
        try do
          :lists.flatmap(fun, [1])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :++, [:abc, []], [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "flatten/1" do
    test "works with empty list" do
      assert :lists.flatten([]) == []
    end

    test "works with non-nested list" do
      assert :lists.flatten([1, 2, 3]) == [1, 2, 3]
    end

    test "works with nested list" do
      assert :lists.flatten([1, [2, [3, 4, 5], 6], 7]) == [1, 2, 3, 4, 5, 6, 7]
    end

    test "deeply nested list" do
      list = deep_char_data(3)
      expected = List.duplicate(1, @deep_nesting) ++ [3] ++ List.duplicate(2, @deep_nesting)

      assert :lists.flatten(list) == expected
    end

    test "raises FunctionClauseError if the argument is not a list" do
      expected_msg = build_function_clause_error_msg(":lists.flatten/1", [:abc])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.flatten(:abc)
      end
    end

    test "raises FunctionClauseError if the argument is an improper list" do
      expected_msg = build_function_clause_error_msg(":lists.do_flatten/2", [5, []])

      assert_error FunctionClauseError,
                   expected_msg,
                   fn ->
                     :lists.flatten([1, [2, 3], 4 | 5])
                   end
    end

    test "raises FunctionClauseError if the argument contains a nested improper list" do
      expected_msg = build_function_clause_error_msg(":lists.do_flatten/2", [4, [5]])

      assert_error FunctionClauseError,
                   expected_msg,
                   fn ->
                     :lists.flatten([1, [2, 3 | 4], 5])
                   end
    end

    test "raises FunctionClauseError if a deeply nested list is improper at the bottom" do
      list = deep_char_data([3 | 4])

      expected_msg =
        build_function_clause_error_msg(":lists.do_flatten/2", [
          4,
          List.duplicate(2, @deep_nesting)
        ])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.flatten(list)
      end
    end

    test "error frame carries args" do
      list = wrap_term(:abc)

      top_frame =
        try do
          :lists.flatten(list)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside lists.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:lists, :flatten, [:abc], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end

    test "error frame carries the continuation in args" do
      list = wrap_term([[2, 3 | 4], 5])

      top_frame =
        try do
          :lists.flatten(list)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside lists.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:lists, :do_flatten, [4, [5]], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end
  end

  describe "flatten/2" do
    test "empty list and empty tail" do
      assert :lists.flatten([], []) == []
    end

    test "empty list and non-empty tail" do
      assert :lists.flatten([], [1, 2, 3]) == [1, 2, 3]
    end

    test "non-nested list and empty tail" do
      assert :lists.flatten([1, 2, 3], []) == [1, 2, 3]
    end

    test "non-nested list and non-empty tail" do
      assert :lists.flatten([1, 2, 3], [4, 5, 6]) == [1, 2, 3, 4, 5, 6]
    end

    test "nested list and non-empty tail" do
      assert :lists.flatten([1, [2, [3, 4]]], [5, 6]) == [1, 2, 3, 4, 5, 6]
    end

    test "deeply nested empty lists" do
      assert :lists.flatten([[], [[]]], [1, 2]) == [1, 2]
    end

    test "deeply nested list and non-empty tail" do
      list = deep_char_data(3)

      expected =
        List.duplicate(1, @deep_nesting) ++ [3] ++ List.duplicate(2, @deep_nesting) ++ [4, 5]

      assert :lists.flatten(list, [4, 5]) == expected
    end

    test "improper tail" do
      assert :lists.flatten([1, 2], [3, 4 | 5]) == [1, 2, 3, 4 | 5]
    end

    test "raises FunctionClauseError if the first argument is not a list" do
      expected_msg = build_function_clause_error_msg(":lists.flatten/2", [:abc, [1, 2]])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.flatten(:abc, [1, 2])
      end
    end

    test "raises FunctionClauseError if the first argument is an improper list" do
      expected_msg = build_function_clause_error_msg(":lists.do_flatten/2", [3, [4, 5]])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.flatten([1, 2 | 3], [4, 5])
      end
    end

    test "raises FunctionClauseError if the first argument contains a nested improper list" do
      expected_msg = build_function_clause_error_msg(":lists.do_flatten/2", [4, [5, 6]])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.flatten([1, [2, 3 | 4]], [5, 6])
      end
    end

    test "raises FunctionClauseError if the second argument is not a list" do
      expected_msg = build_function_clause_error_msg(":lists.flatten/2", [[1, 2], :abc])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.flatten([1, 2], :abc)
      end
    end

    test "error frame carries the continuation in args" do
      list = wrap_term([1 | 2])

      top_frame =
        try do
          :lists.flatten(list, [3])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside lists.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:lists, :do_flatten, [2, [3]], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end
  end

  describe "foldr/3" do
    setup do
      [fun: fn elem, acc -> [elem | acc] end]
    end

    test "reduces empty list", %{fun: fun} do
      assert :lists.foldr(fun, [], []) == []
    end

    test "reduces non-empty list", %{fun: fun} do
      assert :lists.foldr(fun, [], [1, 2, 3]) == [1, 2, 3]
    end

    test "raises FunctionClauseError if the first argument is not an anonymous function" do
      expected_msg = build_function_clause_error_msg(":lists.foldr/3", [:abc, [], []])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.foldr(:abc, [], [])
      end
    end

    test "raises FunctionClauseError if the first argument is an anonymous function with arity different than 2" do
      expected_msg = ~r"""
      no function clause matching in :lists\.foldr/3

      The following arguments were given to :lists\.foldr/3:

          # 1
          #Function<[0-9]+\.[0-9]+/1 in Hologram\.ExJsConsistency\.Erlang\.ListsTest\."test foldr/3 raises FunctionClauseError if the first argument is an anonymous function with arity different than 2"/1>

          # 2
          \[\]

          # 3
          \[\]
      """s

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.foldr(fn x -> x end, [], [])
      end
    end

    test "raises FunctionClauseError if the third argument is not a list", %{fun: fun} do
      expected_msg = ~r"""
      no function clause matching in :lists\.foldr_1/3

      The following arguments were given to :lists\.foldr_1/3:

          # 1
          #Function<[0-9]+.[0-9]+/2 in Hologram\.ExJsConsistency\.Erlang\.ListsTest\.__ex_unit_setup_[0-9]+_0/1>

          # 2
          \[\]

          # 3
          :abc
      """s

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.foldr(fun, [], :abc)
      end
    end

    test "raises FunctionClauseError if the third argument is an improper list", %{fun: fun} do
      expected_msg = ~r"""
      no function clause matching in :lists\.foldr_1/3

      The following arguments were given to :lists\.foldr_1/3:

          # 1
          #Function<[0-9]+.[0-9]+/2 in Hologram\.ExJsConsistency\.Erlang\.ListsTest\.__ex_unit_setup_[0-9]+_0/1>

          # 2
          \[\]

          # 3
          3
      """s

      assert_error FunctionClauseError,
                   expected_msg,
                   fn ->
                     :lists.foldr(fun, [], [1, 2 | 3])
                   end
    end

    test "error frame carries args" do
      fun = wrap_term(:abc)

      top_frame =
        try do
          :lists.foldr(fun, [], [])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside lists.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:lists, :foldr, [:abc, [], []], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end

    test "error frame carries the improper tail in args", %{fun: fun} do
      list = wrap_term([1, 2 | 3])

      top_frame =
        try do
          :lists.foldr(fun, [], list)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside lists.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:lists, :foldr_1, [^fun, [], 3], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end
  end

  describe "keydelete/3" do
    test "returns the original list if tuples list is empty" do
      assert :lists.keydelete(:c, 1, []) == []
    end

    test "single tuple, no match" do
      assert :lists.keydelete(:c, 1, [{:a, 2, 3.0}]) == [{:a, 2, 3.0}]
    end

    test "single tuple, match at first index" do
      assert :lists.keydelete(:a, 1, [{:a, 2, 3.0}]) == []
    end

    test "single tuple, match at middle index" do
      assert :lists.keydelete(:b, 2, [{1, :b, 3.0}]) == []
    end

    test "single tuple, match at last index" do
      assert :lists.keydelete(:c, 3, [{1, 2.0, :c}]) == []
    end

    test "multiple tuples, no match" do
      tuples = [{:a, 2, 3.0}, {:d, :e, :f}, {:g, :h, :i}]

      assert :lists.keydelete(:c, 1, tuples) == [{:a, 2, 3.0}, {:d, :e, :f}, {:g, :h, :i}]
    end

    test "multiple tuples, match first tuple" do
      tuples = [{:a, 2, 3.0}, {:d, :e, :f}, {:g, :h, :i}]

      assert :lists.keydelete(:a, 1, tuples) == [{:d, :e, :f}, {:g, :h, :i}]
    end

    test "multiple tuples, match middle tuple" do
      tuples = [{:d, :e, :f}, {:a, 2, 3.0}, {:g, :h, :i}]

      assert :lists.keydelete(:a, 1, tuples) == [{:d, :e, :f}, {:g, :h, :i}]
    end

    test "multiple tuples, match last tuple" do
      tuples = [{:d, :e, :f}, {:g, :h, :i}, {:a, 2, 3.0}]

      assert :lists.keydelete(:a, 1, tuples) == [{:d, :e, :f}, {:g, :h, :i}]
    end

    test "applies non-strict comparison" do
      assert :lists.keydelete(2, 1, [{2.0}]) == []
    end

    test "raises FunctionClauseError if the second argument (index) is not an integer" do
      expected_msg = build_function_clause_error_msg(":lists.keydelete/3", [:a, 2.0, []])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.keydelete(:a, 2.0, [])
      end
    end

    test "raises FunctionClauseError if the second argument (index) is smaller than 1" do
      expected_msg = build_function_clause_error_msg(":lists.keydelete/3", [:a, 0, []])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.keydelete(:a, 0, [])
      end
    end

    test "raises FunctionClauseError if the third argument (tuples) is not a list" do
      expected_msg = build_function_clause_error_msg(":lists.keydelete3/3", [:a, 1, {{:b}, {:c}}])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.keydelete(:a, 1, {{:b}, {:c}})
      end
    end

    test "raises FunctionClauseError if the third argument (tuples) is an improper list" do
      expected_msg = build_function_clause_error_msg(":lists.keydelete3/3", [:a, 1, {:d}])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.keydelete(:a, 1, [{:b}, {:c} | {:d}])
      end
    end

    test "error frame carries args" do
      index = wrap_term(:abc)

      top_frame =
        try do
          :lists.keydelete(:a, index, [])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside lists.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:lists, :keydelete, [:a, :abc, []], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end

    test "error frame carries args for a non-list third argument" do
      tuples = wrap_term(:abc)

      top_frame =
        try do
          :lists.keydelete(:a, 1, tuples)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside lists.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:lists, :keydelete3, [:a, 1, :abc], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end
  end

  describe "keyfind/3" do
    test "returns the tuple that contains the given value at the given one-based index" do
      assert :lists.keyfind(7, 3, [{1, 2}, :abc, {5, 6, 7}]) == {5, 6, 7}
    end

    test "returns false if there is no tuple that fulfills the given conditions" do
      assert :lists.keyfind(7, 3, [:abc]) == false
    end

    test "raises ArgumentError if the second argument (index) is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an integer"),
                   fn ->
                     :lists.keyfind(:abc, :xyz, [])
                   end
    end

    test "raises ArgumentError if the second argument (index) is smaller than 1" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   fn ->
                     :lists.keyfind(:abc, 0, [])
                   end
    end

    test "raises ArgumentError if the third argument (tuples) is not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a list"),
                   fn ->
                     :lists.keyfind(:abc, 1, :xyz)
                   end
    end

    test "raises ArgumentError if the third argument (tuples) is an improper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a proper list"),
                   fn ->
                     :lists.keyfind(7, 4, [1, 2 | 3])
                   end
    end

    test "returns a matching tuple that comes before an improper tail" do
      assert :lists.keyfind(1, 1, [{1} | :t]) == {1}
    end

    test "returns the first matching tuple when more tuples come before an improper tail" do
      assert :lists.keyfind(1, 1, [{1}, {2} | :t]) == {1}
    end

    test "raises ArgumentError if no tuple before an improper tail matches" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a proper list"),
                   fn ->
                     :lists.keyfind(2, 1, [{1} | :t])
                   end
    end

    test "raises ArgumentError if only the improper tail is a matching tuple" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a proper list"),
                   fn ->
                     :lists.keyfind(1, 1, [{2} | {1}])
                   end
    end

    test "accepts the largest small integer index" do
      assert :lists.keyfind(1, 576_460_752_303_423_487, []) == false
    end

    test "raises ArgumentError if the second argument (index) is not a small integer" do
      assert_error ArgumentError, "argument error", fn ->
        :lists.keyfind(1, 576_460_752_303_423_488, [])
      end
    end

    test "raises ArgumentError for both an out of range index and an improper list" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([
                     {2, "out of range"},
                     {3, "not a proper list"}
                   ]),
                   fn ->
                     :lists.keyfind(1, 0, [{1} | :t])
                   end
    end

    test "raises ArgumentError only for the improper list if the index is not a small integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a proper list"),
                   fn ->
                     :lists.keyfind(1, 576_460_752_303_423_488, [{1} | :t])
                   end
    end

    test "error frame carries args and error_info" do
      index = wrap_term(:xyz)

      top_frame =
        try do
          :lists.keyfind(:abc, index, [])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:lists, :keyfind, [:abc, :xyz, []], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "keymember/3" do
    test "returns true if there is a tuple that fulfills the given conditions" do
      assert :lists.keymember(7, 3, [{1, 2}, :abc, {5, 6, 7}]) == true
    end

    test "returns false if there is no tuple that fulfills the given conditions" do
      assert :lists.keymember(7, 3, [:abc]) == false
    end

    test "raises ArgumentError if the second argument (index) is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an integer"),
                   fn ->
                     :lists.keymember(:abc, :xyz, [])
                   end
    end

    test "raises ArgumentError if the second argument (index) is smaller than 1" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   fn ->
                     :lists.keymember(:abc, 0, [])
                   end
    end

    test "raises ArgumentError if the third argument (tuples) is not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a list"),
                   fn ->
                     :lists.keymember(:abc, 1, :xyz)
                   end
    end

    test "raises ArgumentError if the third argument (tuples) is an improper list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a proper list"),
                   fn ->
                     :lists.keymember(7, 4, [1, 2 | 3])
                   end
    end

    test "returns true if a matching tuple comes before an improper tail" do
      assert :lists.keymember(1, 1, [{1} | :t]) == true
    end

    test "returns true if more tuples follow a match before an improper tail" do
      assert :lists.keymember(1, 1, [{1}, {2} | :t]) == true
    end

    test "raises ArgumentError if no tuple before an improper tail matches" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a proper list"),
                   fn ->
                     :lists.keymember(2, 1, [{1} | :t])
                   end
    end

    test "raises ArgumentError if only the improper tail is a matching tuple" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a proper list"),
                   fn ->
                     :lists.keymember(1, 1, [{2} | {1}])
                   end
    end

    test "accepts the largest small integer index" do
      assert :lists.keymember(1, 576_460_752_303_423_487, []) == false
    end

    test "raises ArgumentError if the second argument (index) is not a small integer" do
      assert_error ArgumentError, "argument error", fn ->
        :lists.keymember(1, 576_460_752_303_423_488, [])
      end
    end

    test "raises ArgumentError for both an out of range index and an improper list" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([
                     {2, "out of range"},
                     {3, "not a proper list"}
                   ]),
                   fn ->
                     :lists.keymember(1, 0, [{1} | :t])
                   end
    end

    test "raises ArgumentError only for the improper list if the index is not a small integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a proper list"),
                   fn ->
                     :lists.keymember(1, 576_460_752_303_423_488, [{1} | :t])
                   end
    end

    test "error frame carries args and error_info" do
      index = wrap_term(:xyz)

      top_frame =
        try do
          :lists.keymember(:abc, index, [])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:lists, :keymember, [:abc, :xyz, []], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "keyreplace/4" do
    test "returns the original list if tuples list is empty" do
      assert :lists.keyreplace(:c, 1, [], {:x}) == []
    end

    test "single tuple, no match" do
      assert :lists.keyreplace(:c, 1, [{:a, 2, 3.0}], {:x}) == [{:a, 2, 3.0}]
    end

    test "single tuple, match at first index" do
      assert :lists.keyreplace(:a, 1, [{:a, 2, 3.0}], {:x}) == [{:x}]
    end

    test "single tuple, match at middle index" do
      assert :lists.keyreplace(:b, 2, [{1, :b, 3.0}], {:x}) == [{:x}]
    end

    test "single tuple, match at last index" do
      assert :lists.keyreplace(:c, 3, [{1, 2.0, :c}], {:x}) == [{:x}]
    end

    test "multiple tuples, no match" do
      tuples = [{:a, 2, 3.0}, {:d, :e, :f}, {:g, :h, :i}]

      assert :lists.keyreplace(:c, 1, tuples, {:x}) == [{:a, 2, 3.0}, {:d, :e, :f}, {:g, :h, :i}]
    end

    test "multiple tuples, match first tuple" do
      tuples = [{:a, 2, 3.0}, {:d, :e, :f}, {:g, :h, :i}]

      assert :lists.keyreplace(:a, 1, tuples, {:x}) == [{:x}, {:d, :e, :f}, {:g, :h, :i}]
    end

    test "multiple tuples, match middle tuple" do
      tuples = [{:d, :e, :f}, {:a, 2, 3.0}, {:g, :h, :i}]

      assert :lists.keyreplace(:a, 1, tuples, {:x}) == [{:d, :e, :f}, {:x}, {:g, :h, :i}]
    end

    test "multiple tuples, match last tuple" do
      tuples = [{:d, :e, :f}, {:g, :h, :i}, {:a, 2, 3.0}]

      assert :lists.keyreplace(:a, 1, tuples, {:x}) == [{:d, :e, :f}, {:g, :h, :i}, {:x}]
    end

    test "applies non-strict comparison" do
      assert :lists.keyreplace(2, 1, [{2.0}], {:x}) == [{:x}]
    end

    test "raises FunctionClauseError if the second argument (index) is not an integer" do
      expected_msg = build_function_clause_error_msg(":lists.keyreplace/4", [:a, 2.0, [], {}])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.keyreplace(:a, 2.0, [], {})
      end
    end

    test "raises FunctionClauseError if the second argument (index) is smaller than 1" do
      expected_msg = build_function_clause_error_msg(":lists.keyreplace/4", [:a, 0, [], {}])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.keyreplace(:a, 0, [], {})
      end
    end

    test "raises FunctionClauseError if the third argument (tuples) is not a list" do
      expected_msg =
        build_function_clause_error_msg(":lists.keyreplace3/4", [:a, 1, {{:b}, {:c}}, {}])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.keyreplace(:a, 1, {{:b}, {:c}}, {})
      end
    end

    test "raises FunctionClauseError if the third argument (tuples) is an improper list" do
      expected_msg = build_function_clause_error_msg(":lists.keyreplace3/4", [:a, 1, {:d}, {}])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.keyreplace(:a, 1, [{:b}, {:c} | {:d}], {})
      end
    end

    test "raises FunctionClauseError if the fourth argument (newTuple) is not a tuple" do
      expected_msg = build_function_clause_error_msg(":lists.keyreplace/4", [:a, 1, [], :x])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.keyreplace(:a, 1, [], :x)
      end
    end

    test "error frame carries args" do
      index = wrap_term(:abc)

      top_frame =
        try do
          :lists.keyreplace(:a, index, [], {})
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside lists.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:lists, :keyreplace, [:a, :abc, [], {}], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end

    test "error frame carries args for a non-list third argument" do
      tuples = wrap_term(:abc)

      top_frame =
        try do
          :lists.keyreplace(:a, 1, tuples, {})
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside lists.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:lists, :keyreplace3, [:a, 1, :abc, {}], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end
  end

  describe "keysearch/3" do
    test "returns a value tuple wrapping the first tuple that fulfills the given conditions" do
      assert :lists.keysearch(1, 1, [:a, {2}, {1, 2}, {1, 3}]) == {:value, {1, 2}}
    end

    test "matches the key at the given index" do
      assert :lists.keysearch(1, 2, [{1}, {0, 1}]) == {:value, {0, 1}}
    end

    test "compares keys with ==" do
      assert :lists.keysearch(1.0, 1, [{1}]) == {:value, {1}}
    end

    test "returns false if there is no tuple that fulfills the given conditions" do
      assert :lists.keysearch(7, 3, [:abc, {7}]) == false
    end

    test "returns a value tuple if a matching tuple comes before an improper tail" do
      assert :lists.keysearch(1, 1, [{1} | :t]) == {:value, {1}}
    end

    test "raises ArgumentError if no tuple before an improper tail matches" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a proper list"),
                   fn ->
                     :lists.keysearch(2, 1, [{1} | :t])
                   end
    end

    test "raises ArgumentError if the second argument (index) is not an integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an integer"),
                   fn ->
                     :lists.keysearch(1, :a, [])
                   end
    end

    test "raises ArgumentError if the second argument (index) is a float" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not an integer"),
                   fn ->
                     :lists.keysearch(1, 1.0, [])
                   end
    end

    test "raises ArgumentError if the second argument (index) is 0" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   fn ->
                     :lists.keysearch(1, 0, [])
                   end
    end

    test "raises ArgumentError if the second argument (index) is negative" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "out of range"),
                   fn ->
                     :lists.keysearch(1, -1, [])
                   end
    end

    test "raises ArgumentError if the second argument (index) is not a small integer" do
      assert_error ArgumentError, "argument error", fn ->
        :lists.keysearch(1, 576_460_752_303_423_488, [])
      end
    end

    test "raises ArgumentError for both an out of range index and an improper list" do
      assert_error ArgumentError,
                   build_multi_argument_error_msg([
                     {2, "out of range"},
                     {3, "not a proper list"}
                   ]),
                   fn ->
                     :lists.keysearch(1, 0, [{1} | :t])
                   end
    end

    test "raises ArgumentError only for the improper list if the index is not a small integer" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a proper list"),
                   fn ->
                     :lists.keysearch(1, 576_460_752_303_423_488, [{1} | :t])
                   end
    end

    test "raises ArgumentError if the third argument (tuples) is not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(3, "not a list"),
                   fn ->
                     :lists.keysearch(1, 1, :x)
                   end
    end

    test "error frame carries args and error_info" do
      index = wrap_term(:xyz)

      top_frame =
        try do
          :lists.keysearch(:abc, index, [])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:lists, :keysearch, [:abc, :xyz, []], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "keysort/2" do
    test "returns the empty list if the input is the empty list" do
      assert :lists.keysort(3, []) === []
    end

    test "returns the unchanged one-element list" do
      assert :lists.keysort(1, [{:a, 2}]) === [{:a, 2}]
    end

    test "returns the unchanged one-element list even if the index is out of range of the tuple" do
      assert :lists.keysort(3, [{:a}]) === [{:a}]
    end

    test "returns the unchanged one-element list even if the element is not a tuple" do
      assert :lists.keysort(3, [:a]) === [:a]
    end

    test "sorts the list by the first element of each tuple" do
      assert :lists.keysort(1, [{:b, 1}, {:a, 2}]) === [{:a, 2}, {:b, 1}]
    end

    test "sorts the list by the middle element of each tuple" do
      assert :lists.keysort(2, [{:a, 2, :c}, {:b, 1, :d}]) === [{:b, 1, :d}, {:a, 2, :c}]
    end

    test "sorts the list by the last element of each tuple" do
      assert :lists.keysort(2, [{:a, 2}, {:b, 1}]) === [{:b, 1}, {:a, 2}]
    end

    test "is stable (preserves order of elements)" do
      tuples = [{4, :h}, {1, :a}, {1, :b}, {3, :f}, {3, :g}, {1, :c}, {1, :d}, {2, :e}]
      result = :lists.keysort(1, tuples)
      expected = [{1, :a}, {1, :b}, {1, :c}, {1, :d}, {2, :e}, {3, :f}, {3, :g}, {4, :h}]

      assert result == expected
    end

    test "raises FunctionClauseError if the first argument is not an integer" do
      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":lists.keysort/2", [1.0, []]),
                   fn -> :lists.keysort(1.0, []) end
    end

    test "raises FunctionClauseError if the first argument is zero integer" do
      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":lists.keysort/2", [0, []]),
                   fn -> :lists.keysort(0, []) end
    end

    test "raises FunctionClauseError if the first argument is a negative integer" do
      assert_error FunctionClauseError,
                   build_function_clause_error_msg(":lists.keysort/2", [-1, []]),
                   fn -> :lists.keysort(-1, []) end
    end

    test "raises CaseClauseError if the second argument is not a list" do
      assert_error CaseClauseError,
                   build_case_clause_error_msg(:a),
                   fn -> :lists.keysort(1, :a) end
    end

    test "raises CaseClauseError if the second argument is a two-element improper list" do
      assert_error CaseClauseError,
                   build_case_clause_error_msg([1 | 2]),
                   fn -> :lists.keysort(1, [1 | 2]) end
    end

    test "raises FunctionClauseError if the second argument is a larger improper list of tuples" do
      expected_msg =
        build_function_clause_error_msg(":lists.keysplit_1/8", [
          1,
          {:a},
          :a,
          {:b},
          :b,
          {:c},
          [],
          []
        ])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.keysort(1, [{:a}, {:b} | {:c}])
      end
    end

    test "raises ArgumentError if the second argument is a larger improper list of non tuples" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a tuple"),
                   fn -> :lists.keysort(1, [1, 2 | 3]) end
    end

    test "raises ArgumentError if an element of the list is not a tuple" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a tuple"),
                   fn -> :lists.keysort(1, [{:a}, :b]) end
    end

    test "raises ArgumentError if the index is out of range for any tuple in the list" do
      assert_error ArgumentError,
                   build_argument_error_msg(1, "out of range"),
                   fn -> :lists.keysort(1, [{:a}, {}]) end
    end

    test "error frame carries args" do
      index = wrap_term(:abc)

      top_frame =
        try do
          :lists.keysort(index, [])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside lists.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:lists, :keysort, [:abc, []], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end

    test "error frame carries args and error_info for a non-tuple element" do
      tuples = wrap_term([{:a}, :x | 3])

      top_frame =
        try do
          :lists.keysort(1, tuples)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame == {:erlang, :element, [1, :x], [error_info: %{module: :erl_erts_errors}]}
    end
  end

  describe "keystore/4" do
    test "appends the new tuple if tuples list is empty" do
      assert :lists.keystore(:c, 1, [], {:x}) == [{:x}]
    end

    test "single tuple, no match" do
      assert :lists.keystore(:c, 1, [{:a, 2, 3.0}], {:x}) == [{:a, 2, 3.0}, {:x}]
    end

    test "single tuple, match at first index" do
      assert :lists.keystore(:a, 1, [{:a, 2, 3.0}], {:x}) == [{:x}]
    end

    test "single tuple, match at middle index" do
      assert :lists.keystore(:b, 2, [{1, :b, 3.0}], {:x}) == [{:x}]
    end

    test "single tuple, match at last index" do
      assert :lists.keystore(:c, 3, [{1, 2.0, :c}], {:x}) == [{:x}]
    end

    test "multiple tuples, no match" do
      tuples = [{:a, 2, 3.0}, {:d, :e, :f}, {:g, :h, :i}]

      assert :lists.keystore(:c, 1, tuples, {:x}) == [
               {:a, 2, 3.0},
               {:d, :e, :f},
               {:g, :h, :i},
               {:x}
             ]
    end

    test "multiple tuples, match first tuple" do
      tuples = [{:a, 2, 3.0}, {:d, :e, :f}, {:g, :h, :i}]

      assert :lists.keystore(:a, 1, tuples, {:x}) == [{:x}, {:d, :e, :f}, {:g, :h, :i}]
    end

    test "multiple tuples, match middle tuple" do
      tuples = [{:d, :e, :f}, {:a, 2, 3.0}, {:g, :h, :i}]

      assert :lists.keystore(:a, 1, tuples, {:x}) == [{:d, :e, :f}, {:x}, {:g, :h, :i}]
    end

    test "multiple tuples, match last tuple" do
      tuples = [{:d, :e, :f}, {:g, :h, :i}, {:a, 2, 3.0}]

      assert :lists.keystore(:a, 1, tuples, {:x}) == [{:d, :e, :f}, {:g, :h, :i}, {:x}]
    end

    test "skips tuple when its size is smaller than the index" do
      tuples = [{:a}, {:b, :a, :c}]

      assert :lists.keystore(:a, 2, tuples, {:x}) == [{:a}, {:x}]
    end

    test "replaces only the first matching tuple" do
      tuples = [{:a, 1}, {:a, 2}]

      assert :lists.keystore(:a, 1, tuples, {:x}) == [{:x}, {:a, 2}]
    end

    test "applies non-strict comparison" do
      assert :lists.keystore(2, 1, [{2.0}], {:x}) == [{:x}]
    end

    test "raises FunctionClauseError if the second argument (index) is not an integer" do
      expected_msg = build_function_clause_error_msg(":lists.keystore/4", [:a, 2.0, [], {}])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.keystore(:a, 2.0, [], {})
      end
    end

    test "raises FunctionClauseError if the second argument (index) is smaller than 1" do
      expected_msg = build_function_clause_error_msg(":lists.keystore/4", [:a, 0, [], {}])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.keystore(:a, 0, [], {})
      end
    end

    test "raises FunctionClauseError if the third argument (tuples) is not a list" do
      expected_msg =
        build_function_clause_error_msg(":lists.keystore2/4", [:a, 1, {{:b}, {:c}}, {}])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.keystore(:a, 1, {{:b}, {:c}}, {})
      end
    end

    test "raises FunctionClauseError if the third argument (tuples) is an improper list" do
      expected_msg = build_function_clause_error_msg(":lists.keystore2/4", [:a, 1, {:d}, {}])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.keystore(:a, 1, [{:b}, {:c} | {:d}], {})
      end
    end

    test "raises FunctionClauseError if the fourth argument (newTuple) is not a tuple" do
      expected_msg = build_function_clause_error_msg(":lists.keystore/4", [:a, 1, [], :x])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.keystore(:a, 1, [], :x)
      end
    end

    test "error frame carries args" do
      index = wrap_term(:abc)

      top_frame =
        try do
          :lists.keystore(:a, index, [], {})
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside lists.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:lists, :keystore, [:a, :abc, [], {}], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end

    test "error frame carries args for a non-list third argument" do
      tuples = wrap_term(:abc)

      top_frame =
        try do
          :lists.keystore(:a, 1, tuples, {})
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside lists.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:lists, :keystore2, [:a, 1, :abc, {}], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end
  end

  describe "map/2" do
    setup do
      [fun: fn elem -> elem * 10 end]
    end

    test "maps empty list", %{fun: fun} do
      assert :lists.map(fun, []) == []
    end

    test "maps non-empty list", %{fun: fun} do
      assert :lists.map(fun, [1, 2, 3]) == [10, 20, 30]
    end

    test "raises FunctionClauseError if the first argument is not an anonymous function" do
      expected_msg = build_function_clause_error_msg(":lists.map/2", [:abc, []])

      assert_error FunctionClauseError, expected_msg, fn -> :lists.map(:abc, []) end
    end

    # Client error message is intentionally different than server error message.
    test "raises FunctionClauseError if the first argument is an anonymous function with arity different than 1" do
      expected_msg = ~r"""
      no function clause matching in :lists\.map/2

      The following arguments were given to :lists\.map/2:

          # 1
          #Function<[0-9]+\.[0-9]+/2 in Hologram\.ExJsConsistency\.Erlang\.ListsTest\."test map/2 raises FunctionClauseError if the first argument is an anonymous function with arity different than 1"/1>

          # 2
          \[\]
      """s

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.map(fn x, y -> x + y end, [])
      end
    end

    test "raises CaseClauseError if the second argument is not a list", %{fun: fun} do
      assert_error CaseClauseError, build_case_clause_error_msg(:abc), fn ->
        :lists.map(fun, :abc)
      end
    end

    # Client error message is intentionally different than server error message.
    test "raises FunctionClauseError if the second argument is an improper list", %{fun: fun} do
      expected_msg = ~r"""
      no function clause matching in :lists\.map_1/2

      The following arguments were given to :lists\.map_1/2:

          # 1
          #Function<[0-9]+\.[0-9]+/1 in Hologram\.ExJsConsistency\.Erlang\.ListsTest\.__ex_unit_setup_[0-9]+_0/1>

          # 2
          3
      """s

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.map(fun, [1, 2 | 3])
      end
    end

    test "error frame carries args" do
      fun = wrap_term(:abc)

      top_frame =
        try do
          :lists.map(fun, [])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside lists.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:lists, :map, [:abc, []], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end

    test "error frame carries the improper tail in args", %{fun: fun} do
      list = wrap_term([1, 2 | 3])

      top_frame =
        try do
          :lists.map(fun, list)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside lists.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:lists, :map_1, [^fun, 3], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end
  end

  describe "mapfoldl/3" do
    setup do
      [fun: fn elem, acc -> {elem * 10, acc + elem} end]
    end

    test "mapfolds empty list", %{fun: fun} do
      assert :lists.mapfoldl(fun, 0, []) == {[], 0}
    end

    test "mapfolds non-empty list", %{fun: fun} do
      assert :lists.mapfoldl(fun, 0, [1, 2, 3]) == {[10, 20, 30], 6}
    end

    test "raises FunctionClauseError if the first argument is not an anonymous function" do
      expected_msg =
        build_function_clause_error_msg(":lists.mapfoldl/3", [:abc, 0, []])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.mapfoldl(:abc, 0, [])
      end
    end

    test "raises FunctionClauseError if the first argument is an anonymous function with arity different than 2" do
      expected_msg = ~r"""
      no function clause matching in :lists\.mapfoldl/3

      The following arguments were given to :lists\.mapfoldl/3:

          # 1
          #Function<[0-9]+\.[0-9]+/1 in Hologram\.ExJsConsistency\.Erlang\.ListsTest\."test mapfoldl/3 raises FunctionClauseError if the first argument is an anonymous function with arity different than 2"/1>

          # 2
          0

          # 3
          \[\]
      """s

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.mapfoldl(fn elem -> elem end, 0, [])
      end
    end

    test "raises FunctionClauseError if the third argument is not a list", %{fun: fun} do
      expected_msg =
        build_function_clause_error_msg(":lists.mapfoldl_1/3", [fun, 0, :abc])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.mapfoldl(fun, 0, :abc)
      end
    end

    test "raises FunctionClauseError if the third argument is an improper list", %{fun: fun} do
      expected_msg = ~r"""
      no function clause matching in :lists\.mapfoldl_1/3

      The following arguments were given to :lists\.mapfoldl_1/3:

          # 1
          #Function<[0-9]+\.[0-9]+/2 in Hologram\.ExJsConsistency\.Erlang\.ListsTest\.__ex_unit_setup_[0-9]+_0/1>

          # 2
          3

          # 3
          3
      """s

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.mapfoldl(fun, 0, [1, 2 | 3])
      end
    end

    test "raises MatchError if the anonymous function does not return a 2-element tuple" do
      assert_error MatchError, build_match_error_msg(1), fn ->
        :lists.mapfoldl(fn elem, acc -> elem + acc end, 0, [1])
      end
    end

    test "error frame carries args" do
      fun = wrap_term(:abc)

      top_frame =
        try do
          :lists.mapfoldl(fun, 0, [])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside lists.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:lists, :mapfoldl, [:abc, 0, []], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end

    test "error frame carries the folded accumulator and the improper tail in args", %{fun: fun} do
      list = wrap_term([1, 2 | 3])

      top_frame =
        try do
          :lists.mapfoldl(fun, 0, list)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside lists.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:lists, :mapfoldl_1, [^fun, 3, 3], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end
  end

  describe "member/2" do
    test "is a member of a proper list" do
      assert :lists.member(2, [1, 2, 3]) == true
    end

    test "is a non-last member of an improper list" do
      assert :lists.member(2, wrap_term([1, 2 | 3])) == true
    end

    test "is the last member of an improper list" do
      assert_error ArgumentError, build_argument_error_msg(2, "not a proper list"), fn ->
        :lists.member(3, wrap_term([1, 2 | 3]))
      end
    end

    test "is not a member of a proper list" do
      assert :lists.member(4, [1, 2, 3]) == false
    end

    test "is not a member of an improper list" do
      assert_error ArgumentError, build_argument_error_msg(2, "not a proper list"), fn ->
        :lists.member(4, wrap_term([1, 2 | 3]))
      end
    end

    test "uses strict equality" do
      assert :lists.member(2, [1, 2.0, 3]) == false
    end

    test "raises ArgumentError if the second argument is not a list" do
      assert_error ArgumentError,
                   build_argument_error_msg(2, "not a list"),
                   fn ->
                     :lists.member(2, wrap_term(:abc))
                   end
    end

    test "error frame carries args and error_info" do
      list = wrap_term(:abc)

      top_frame =
        try do
          :lists.member(2, list)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:lists, :member, [2, :abc], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "reverse/2" do
    test "1st arg = [1, 2], 2nd arg = [3, 4]" do
      assert :lists.reverse([1, 2], [3, 4]) == [2, 1, 3, 4]
    end

    test "1st arg = [1, 2], 2nd arg = [3 | 4]" do
      assert :lists.reverse([1, 2], [3 | 4]) == [2, 1, 3 | 4]
    end

    test "1st arg = [1, 2], 2nd arg = []" do
      assert :lists.reverse([1, 2], []) == [2, 1]
    end

    test "1st arg = [1, 2], 2nd arg = 5" do
      assert :lists.reverse([1, 2], 5) == [2, 1 | 5]
    end

    test "1st arg is an improper list" do
      assert_error ArgumentError, build_argument_error_msg(1, "not a proper list"), fn ->
        :lists.reverse([1 | 2], [3, 4])
      end
    end

    test "1st arg = [], 2nd arg = [3, 4]" do
      assert :lists.reverse([], [3, 4]) == [3, 4]
    end

    test "1st arg = [], 2nd arg = [3 | 4]" do
      assert :lists.reverse([], [3 | 4]) == [3 | 4]
    end

    test "1st arg = [], 2nd arg = []" do
      assert :lists.reverse([], []) == []
    end

    test "1st arg = [], 2nd arg = 5" do
      assert :lists.reverse([], 5) == 5
    end

    test "1st arg is not a list" do
      assert_error ArgumentError, build_argument_error_msg(1, "not a list"), fn ->
        :lists.reverse(5, [3, 4])
      end
    end

    test "error frame carries args and error_info" do
      list = wrap_term(5)

      top_frame =
        try do
          :lists.reverse(list, [3, 4])
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      assert top_frame ==
               {:lists, :reverse, [5, [3, 4]], [error_info: %{module: :erl_stdlib_errors}]}
    end
  end

  describe "sort/1" do
    test "sorts items in the list" do
      assert :lists.sort([:a, 4, 3.0, :b, 1, 2.0]) == [1, 2.0, 3.0, 4, :a, :b]
    end

    test "raises FunctionClauseError if the argument is not a list" do
      expected_msg = build_function_clause_error_msg(":lists.sort/1", [:abc])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.sort(:abc)
      end
    end

    test "raises FunctionClauseError if the argument is an improper list" do
      expected_msg = build_function_clause_error_msg(":lists.split_1/5", [1, 2, 3, [], []])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.sort([1, 2 | 3])
      end
    end

    test "raises FunctionClauseError in split_2 if the first comparison is false" do
      expected_msg = build_function_clause_error_msg(":lists.split_2/5", [2, 1, :x, [], []])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.sort([2, 1 | :x])
      end
    end

    test "error frame carries args" do
      list = wrap_term(:abc)

      top_frame =
        try do
          :lists.sort(list)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside lists.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:lists, :sort, [:abc], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end

    test "error frame carries the split state in args for a two-element improper list" do
      list = wrap_term([1, 2 | 3])

      top_frame =
        try do
          :lists.sort(list)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside lists.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:lists, :split_1, [1, 2, 3, [], []], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end
  end

  describe "sort/2" do
    setup do
      [fun: fn a, b -> a <= b end]
    end

    test "sorts list using custom comparison function", %{fun: fun} do
      assert :lists.sort(fun, [3, 1, 4, 2]) == [1, 2, 3, 4]
    end

    test "returns empty list when sorting empty list", %{fun: fun} do
      assert :lists.sort(fun, []) == []
    end

    test "returns same list when sorting single element list", %{fun: fun} do
      assert :lists.sort(fun, [5]) == [5]
    end

    test "returns same list when already sorted", %{fun: fun} do
      assert :lists.sort(fun, [1, 2, 3, 4]) == [1, 2, 3, 4]
    end

    test "preserves duplicate elements", %{fun: fun} do
      assert :lists.sort(fun, [3, 1, 2, 1, 3]) == [1, 1, 2, 3, 3]
    end

    test "sorts list in reverse order" do
      fun = fn a, b -> a >= b end

      assert :lists.sort(fun, [3, 1, 4, 2]) == [4, 3, 2, 1]
    end

    test "keeps equal elements in order for a less-or-equal fun" do
      fun = fn {a, _tag_a}, {b, _tag_b} -> a <= b end
      list = [{1, :a}, {0, :b}, {1, :c}, {0, :d}, {1, :e}]

      assert :lists.sort(fun, list) == [{0, :b}, {0, :d}, {1, :a}, {1, :c}, {1, :e}]
    end

    test "reverses equal elements for a less-than fun" do
      fun = fn {a, _tag_a}, {b, _tag_b} -> a < b end
      list = [{1, :a}, {0, :b}, {1, :c}, {0, :d}, {1, :e}]

      assert :lists.sort(fun, list) == [{0, :d}, {0, :b}, {1, :e}, {1, :c}, {1, :a}]
    end

    test "raises BadFunctionError if the first argument is not a function" do
      expected_msg = "expected a function, got: :abc"

      assert_error BadFunctionError, expected_msg, fn ->
        :lists.sort(:abc, [1, 2])
      end
    end

    test "raises BadArityError if the first argument is a function with wrong arity" do
      expected_msg = ~r/with arity 1 called with 2 arguments \(\d+, \d+\)/

      assert_error BadArityError, expected_msg, fn ->
        :lists.sort(fn x -> x end, [1, 2])
      end
    end

    test "raises FunctionClauseError if the second argument is not a list", %{fun: fun} do
      expected_msg = build_function_clause_error_msg(":lists.sort/2", [fun, :abc])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.sort(fun, :abc)
      end
    end

    test "raises FunctionClauseError if the second argument is an improper list with 2 elements",
         %{fun: fun} do
      expected_msg = build_function_clause_error_msg(":lists.sort/2", [fun, [1 | 2]])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.sort(fun, [1 | 2])
      end
    end

    test "raises FunctionClauseError if the second argument is an improper list with at least 3 elements",
         %{
           fun: fun
         } do
      expected_msg = build_function_clause_error_msg(":lists.fsplit_1/6", [2, 1, fun, 3, [], []])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.sort(fun, [1, 2 | 3])
      end
    end

    test "raises FunctionClauseError in fsplit_2 if the first comparison is false", %{fun: fun} do
      expected_msg = build_function_clause_error_msg(":lists.fsplit_2/6", [1, 2, fun, :x, [], []])

      assert_error FunctionClauseError, expected_msg, fn ->
        :lists.sort(fun, [2, 1 | :x])
      end
    end

    test "raises CaseClauseError if the function returns a non-boolean" do
      fun = fn _a, _b -> :x end

      assert_error CaseClauseError, build_case_clause_error_msg(:x), fn ->
        :lists.sort(fun, [3, 1, 2])
      end
    end

    test "raises CaseClauseError if the function returns a non-boolean for a two-element improper list" do
      fun = fn _a, _b -> :x end

      assert_error CaseClauseError, build_case_clause_error_msg(:x), fn ->
        :lists.sort(fun, [1, 2 | 3])
      end
    end

    test "raises CaseClauseError if the function returns a non-boolean for a longer improper list" do
      fun = fn _a, _b -> :x end

      assert_error CaseClauseError, build_case_clause_error_msg(:x), fn ->
        :lists.sort(fun, [1, 2, 3 | 4])
      end
    end

    test "error frame carries args", %{fun: fun} do
      list = wrap_term(:abc)

      top_frame =
        try do
          :lists.sort(fun, list)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside lists.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:lists, :sort, [^fun, :abc], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end

    test "error frame carries the split state in args for a two-element improper list", %{
      fun: fun
    } do
      list = wrap_term([1, 2 | 3])

      top_frame =
        try do
          :lists.sort(fun, list)
        rescue
          _error -> hd(wrap_term(__STACKTRACE__))
        end

      # The server implements this function in Erlang code inside lists.erl,
      # so its frame location also carries the OTP-internal file and line,
      # which the client doesn't mirror.
      assert {:lists, :fsplit_1, [2, 1, ^fun, 3, [], []], location} = wrap_term(top_frame)
      assert location[:error_info] == nil
    end
  end
end
