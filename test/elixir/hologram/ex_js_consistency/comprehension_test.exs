defmodule Hologram.ExJsConsistency.ComprehensionTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/interpreter_test.mjs
  (comprehension() and comprehensionReduce() sections)
  and a related feature test in test/features/test/control_flow/comprehension_test.exs.
  Always update all three together.

  The mirroring is not complete yet - this file covers only the dependent-generator,
  position-sensitive-filter, bitstring generator, failing generator guard, option match,
  and reducer tests.
  See the TODO below for the remaining JavaScript tests that still need Elixir mirrors.
  """
  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

  # TODO: mirror the remaining behavioral tests from the comprehension() section
  # of test/javascript/interpreter_test.mjs:
  # - enumerable generator: generates combinations of enumerables items
  # - enumerable generator: ignores enumerable items that don't match the pattern
  # - guards: single guard
  # - guards: multiple guards
  # - guards: can access variables from comprehension outer scope
  # - guards: can access variables pattern matched in preceding guards
  # - filters: remove combinations that don't fullfill specified conditions
  # - filters: can access variables from comprehension outer scope
  # - unique: non-unique items are removed if 'uniq' option is set to true
  # - mapper: can access variables from comprehension outer scope
  # - mapper: uses Enum.into/2 to insert the comprehension result into a collectable

  describe "enumerable generator" do
    test "can use variables bound by an earlier generator" do
      result = for x <- [1, 2], y <- [x, x + 10], do: {x, y}

      assert result == [{1, 1}, {1, 11}, {2, 2}, {2, 12}]
    end

    test "a match in a generator's enumerable doesn't drop items" do
      result = for z <- elem({y, y} = {[1, 3], [1, 3]}, 0), do: z

      assert result == [1, 3]
    end

    test "a match in a later generator's enumerable doesn't reach later qualifiers" do
      y = 5

      result = for x <- [1], z <- elem({y, y} = {[x], [x]}, 0), do: {z, y}

      assert result == [{1, 5}]
    end

    test "a match left pending before the comprehension doesn't drop items" do
      result = {w = 1, for(z <- [1, 3], do: z)}

      assert result == {1, [1, 3]}
      assert w == 1
    end
  end

  describe "bitstring generator" do
    test "iterates in pattern-sized steps" do
      result = for <<(x <- <<1, 2, 3>>)>>, do: x

      assert result == [1, 2, 3]
    end

    test "binds multiple segments per step" do
      result = for <<a::8, (b::8 <- <<1, 2, 3, 4>>)>>, do: {a, b}

      assert result == [{1, 2}, {3, 4}]
    end

    test "matches segments narrower than a byte" do
      result = for <<(x::4 <- <<0xAB>>)>>, do: x

      assert result == [10, 11]
    end

    test "generates combinations of bitstring generators" do
      result = for <<(x <- <<1, 2>>)>>, <<(y <- <<3, 4>>)>>, do: {x, y}

      assert result == [{1, 3}, {1, 4}, {2, 3}, {2, 4}]
    end

    test "can use variables bound by an earlier generator" do
      result = for x <- [<<1, 2>>, <<3>>], <<y <- x>>, do: y

      assert result == [1, 2, 3]
    end

    test "skips an element that doesn't match its pattern" do
      result = for <<1::8, (y::8 <- <<1, 5, 2, 6, 1, 7>>)>>, do: y

      assert result == [5, 7]
    end

    test "skips an element by a string literal's byte width" do
      result = for <<"ab", x::8 <- "abXcdYabZ">>, do: x

      assert result == [?X, ?Z]
    end

    test "skips a utf8 string literal by its code points" do
      result = for <<"é"::utf8, (x::8 <- <<"é", 1, ?a, 2, "é", 3>>)>>, do: x

      assert result == [1, 3]
    end

    test "skips an element by a utf8 segment's code point width" do
      result = for <<?a::utf8, (x::8 <- <<?a, 1, 0xC3, 0xA9, 2, ?a, 3>>)>>, do: x

      assert result == [1, 3]
    end

    test "skips a float segment by its default size" do
      result = for <<1.0::float, (x::8 <- <<2.0::float, 1, 1.0::float, 2>>)>>, do: x

      assert result == [2]
    end

    test "skips an element whose pinned value doesn't match" do
      a = 1

      result = for <<^a::8, (y::8 <- <<1, 5, 2, 6, 1, 7>>)>>, do: y

      assert result == [5, 7]
    end

    test "skips by the width of a pinned value its binary segment can't build" do
      x = wrap_term(<<1::3>>)

      result = for <<^x::binary, (y <- <<1, 2, 3, 4>>)>>, do: y

      assert result == []
    end

    test "skips an element whose pinned size doesn't fit" do
      s = 1

      result = for <<x::binary-size(^s), (0 <- <<?a, 0, ?b, 1, ?c, 0>>)>>, do: x

      assert result == ["a", "c"]
    end

    test "skips an element that doesn't match its pattern when the unique flag is set" do
      result = for <<1::8, (y::8 <- <<1, 5, 2, 6, 1, 7, 1, 5>>)>>, uniq: true, do: y

      assert result == [5, 7]
    end

    test "skips an element whose pinned size doesn't fit when the unique flag is set" do
      s = 1

      result =
        for <<x::binary-size(^s), (0 <- <<?a, 0, ?b, 1, ?c, 0, ?a, 0>>)>>, uniq: true, do: x

      assert result == ["a", "c"]
    end

    test "skips an element that doesn't match its pattern when collecting into a map" do
      result = for <<1::8, (y::8 <- <<1, 5, 2, 6, 1, 7>>)>>, into: %{}, do: {y, true}

      assert result == %{5 => true, 7 => true}
    end

    test "skips an element whose pinned size doesn't fit when collecting into a map" do
      s = 1

      result =
        for <<x::binary-size(^s), (0 <- <<?a, 0, ?b, 1, ?c, 0>>)>>, into: %{}, do: {x, true}

      assert result == %{"a" => true, "c" => true}
    end

    test "stops when the bits left are too few to skip" do
      result = for <<1::8, (y::8 <- <<1, 5, 2, 6, 1, 7, 2>>)>>, do: y

      assert result == [5, 7]
    end

    test "stops at an element that can't be skipped" do
      result = for <<x::utf8, (0 <- <<?a, 0, ?b, 1, ?c, 0, 0xFF, 0, ?d, 0>>)>>, do: x

      assert result == [?a, ?c]
    end

    test "discards leftover bits that don't fill the pattern" do
      result = for <<(x::8 <- <<1, 2, 3::4>>)>>, do: x

      assert result == [1, 2]
    end

    test "returns an empty result for an empty bitstring" do
      result = for <<(x <- <<>>)>>, do: x

      assert result == []
    end

    test "composes with filters" do
      result = for <<(x <- <<1, 2, 3>>)>>, rem(x, 2) == 1, do: x

      assert result == [1, 3]
    end

    test "removes duplicate results when the unique flag is set" do
      result = for <<(x <- <<1, 2, 1>>)>>, uniq: true, do: x

      assert result == [1, 2]
    end

    test "raises ErlangError if the source is not a bitstring" do
      assert_error ErlangError, "Erlang error: {:bad_generator, [1, 2]}", fn ->
        for <<x <- wrap_term([1, 2])>>, do: x
      end
    end

    test "the raised error carries the source it couldn't generate from" do
      error =
        try do
          for <<x <- wrap_term([1, 2])>>, do: x
        rescue
          error -> error
        end

      assert error.original == {:bad_generator, [1, 2]}
    end

    test "a match in the source doesn't drop items" do
      result = for <<b <- elem({y, y} = {<<1, 2>>, <<1, 2>>}, 0)>>, do: b

      assert result == [1, 2]
    end
  end

  # A generator's guards don't follow the rule of clause guards: a raise or a non-boolean
  # value reaches the caller instead of skipping the item.
  describe "guards" do
    test "errors raised inside generators are not caught" do
      expected_msg = build_argument_error_msg(1, "not a nonempty list")

      assert_error ArgumentError, expected_msg, fn ->
        for x when hd(x) === 1 <- wrap_term([[], [1]]), do: x
      end
    end

    test "raises BadMapError when a guard reads a field of nil" do
      assert_error BadMapError, build_bad_map_error_msg(nil), fn ->
        for x when x.my_field === 1 <- wrap_term([nil]), do: x
      end
    end

    test "raises CaseClauseError when a single guard is not a boolean" do
      assert_error CaseClauseError, build_case_clause_error_msg(nil), fn ->
        for x when x <- wrap_term([nil]), do: x
      end
    end

    test "raises ArgumentError when a guard followed by another one is not a boolean" do
      assert_error ArgumentError, "argument error: nil", fn ->
        for x when x when is_atom(x) <- wrap_term([nil]), do: x
      end
    end

    test "raises CaseClauseError when the last of multiple guards is not a boolean" do
      assert_error CaseClauseError, build_case_clause_error_msg(nil), fn ->
        for x when is_integer(x) when x <- wrap_term([nil]), do: x
      end
    end

    test "doesn't evaluate the guards after one that holds" do
      result = for x when is_atom(x) when hd(x) <- wrap_term([nil]), do: x

      assert result == [nil]
    end
  end

  describe "filters" do
    test "placed between generators prunes the branch before the next generator runs" do
      result = for x <- [[1, 2], :nope, [3]], is_list(x), y <- x, do: y

      assert result == [1, 2, 3]
    end

    test "binds variables that later filters and the mapper can use" do
      result = for x <- [1, 2], y = x * 2, y < 3, do: {x, y}

      assert result == [{1, 2}]
    end

    test "binds variables that a later generator can use" do
      result = for x <- [1, 2], y = x, z <- [y], do: z

      assert result == [1, 2]
    end

    test "a variable a filter binds shadows the outer one only inside the comprehension" do
      y = 100

      result = for x <- [1, 2], y = x * 2, do: y

      assert result == [2, 4]
      assert y == 100
    end
  end

  describe "mapper" do
    test "can access variables bound in the into: option" do
      result = for x <- [1, 2], into: y = [], do: {x, y}

      assert result == [{1, []}, {2, []}]
    end
  end

  describe "reducer" do
    test "accumulates over a single enumerable generator" do
      result =
        for x <- [1, 2, 3], reduce: 0 do
          acc -> acc + x
        end

      assert result == 6
    end

    test "accumulates over a bitstring generator" do
      result =
        for <<(x <- <<1, 2, 3>>)>>, reduce: 0 do
          acc -> acc + x
        end

      assert result == 6
    end

    test "accumulates over multiple enumerable generators" do
      result =
        for x <- [1, 2], y <- [10, 20], reduce: 0 do
          acc -> acc + x * y
        end

      assert result == 90
    end

    test "skips an element that doesn't match its pattern" do
      result =
        for <<1::8, (y::8 <- <<1, 5, 2, 6, 1, 7>>)>>, reduce: [] do
          acc -> [y | acc]
        end

      assert result == [7, 5]
    end

    test "skips an element whose pinned size doesn't fit" do
      s = 1

      result =
        for <<x::binary-size(^s), (0 <- <<?a, 0, ?b, 1, ?c, 0>>)>>, reduce: [] do
          acc -> [x | acc]
        end

      assert result == ["c", "a"]
    end

    test "returns the initial value when the enumerable generator is empty" do
      result =
        for x <- [], reduce: 100 do
          acc -> acc + x
        end

      assert result == 100
    end

    test "returns the initial value when filters reject all items" do
      result =
        for x <- [1, 2], x > 10, reduce: 200 do
          acc -> acc + x
        end

      assert result == 200
    end

    test "filters limit which items update the accumulator" do
      result =
        for x <- [1, 2, 3, 4], rem(x, 2) == 0, reduce: 300 do
          acc -> acc + x
        end

      assert result == 306
    end

    test "filters bind variables that later filters and the reducer clauses can use" do
      result =
        for x <- [1, 2], y = x * 2, y < 3, reduce: 0 do
          acc -> acc + y
        end

      assert result == 2
    end

    test "dispatches to the clause matching the accumulator" do
      result =
        for x <- [1, 2, 3], reduce: 0 do
          0 -> x
          acc -> acc * 10 + x
        end

      assert result == 123
    end

    test "dispatches to the clause whose guards pass" do
      result =
        for x <- [1, 2, 3], reduce: 0 do
          acc when acc <= 1 -> acc + x
          acc -> acc + x * 10
        end

      assert result == 33
    end

    test "moves on to the next clause when a guard raises" do
      result =
        for x <- [1, 2], reduce: wrap_term([]) do
          acc when hd(acc) === 2 -> :first
          acc -> [x | acc]
        end

      assert result == [2, 1]
    end

    test "reducer clauses can access variables from comprehension outer scope" do
      a = 1

      result =
        for x <- [10, 20], reduce: 0 do
          acc -> acc + x + a
        end

      assert result == 32
    end

    test "reducer clauses can access variables bound in the reduce: option" do
      result =
        for x <- [1, 2], reduce: y = 0 do
          acc -> acc + x + y
        end

      assert result == 3
    end

    test "raises CaseClauseError when no clause matches the accumulator" do
      assert_error CaseClauseError, build_case_clause_error_msg(0), fn ->
        for x <- [1], reduce: 0 do
          :nomatch -> x
        end
      end
    end
  end
end
