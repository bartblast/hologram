defmodule HologramFeatureTests.ControlFlow.ComprehensionTest do
  use HologramFeatureTests.TestCase, async: true

  alias HologramFeatureTests.ControlFlow.ComprehensionPage

  # IMPORTANT!
  # Each feature test has a related JavaScript test in test/javascript/interpreter_test.mjs
  # (comprehension() and comprehensionReduce() sections)
  # and a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/comprehension_test.exs.
  # Always update all three together.
  #
  # The mirroring is not complete yet - this file covers only the dependent-generator,
  # position-sensitive-filter, bitstring generator, failing generator guard, option match,
  # and reducer tests.

  # TODO: mirror the remaining behavioral tests from the comprehension()
  # and comprehensionReduce() sections of test/javascript/interpreter_test.mjs:
  # - enumerable generator: generates combinations of enumerables items
  # - enumerable generator: ignores enumerable items that don't match the pattern
  # - bitstring generator: matches segments narrower than a byte
  # - bitstring generator: generates combinations of bitstring generators
  # - bitstring generator: can use variables bound by an earlier generator
  # - bitstring generator: returns an empty result for an empty bitstring
  # - bitstring generator: removes duplicate results when the unique flag is set
  # - bitstring generator: raises ErlangError if the source is not a bitstring
  # - bitstring generator: skips an element by a string literal's byte width
  # - bitstring generator: skips a utf8 string literal by its code points
  # - bitstring generator: skips an element by a utf8 segment's code point width
  # - bitstring generator: skips a float segment by its default size
  # - bitstring generator: skips an element whose pinned value doesn't match
  # - bitstring generator: skips by the width of a pinned value its binary segment can't build
  # - bitstring generator: skips an element whose pinned size doesn't fit
  # - bitstring generator: skips an element that doesn't match its pattern when the unique flag is set
  # - bitstring generator: skips an element whose pinned size doesn't fit when the unique flag is set
  # - bitstring generator: skips an element that doesn't match its pattern when collecting into a map
  # - bitstring generator: skips an element whose pinned size doesn't fit when collecting into a map
  # - bitstring generator: stops when the bits left are too few to skip
  # - bitstring generator: stops at an element that can't be skipped
  # - guards: single guard
  # - guards: multiple guards
  # - guards: can access variables from comprehension outer scope
  # - guards: can access variables pattern matched in preceding guards
  # - filters: remove combinations that don't fullfill specified conditions
  # - filters: can access variables from comprehension outer scope
  # - unique: non-unique items are removed if 'uniq' option is set to true
  # - mapper: can access variables from comprehension outer scope
  # - mapper: uses Enum.into/2 to insert the comprehension result into a collectable
  # - reducer: skips an element whose pinned size doesn't fit

  describe "enumerable generator" do
    feature "can use variables bound by an earlier generator", %{session: session} do
      session
      |> visit(ComprehensionPage)
      |> click(button("Dependent generator"))
      |> assert_text(css("#result"), "[{1, 1}, {1, 11}, {2, 2}, {2, 12}]")
    end

    feature "matches a struct pattern", %{session: session} do
      session
      |> visit(ComprehensionPage)
      |> click(button("Generator with struct pattern"))
      |> assert_text(css("#result"), "[10, 20]")
    end

    feature "ignores items that don't match a struct pattern", %{session: session} do
      session
      |> visit(ComprehensionPage)
      |> click(button("Struct filtering in generator"))
      |> assert_text(css("#result"), "[1, 3]")
    end

    feature "a match in a generator's enumerable doesn't drop items", %{session: session} do
      session
      |> visit(ComprehensionPage)
      |> click(button("Generator with matching source"))
      |> assert_text(css("#result"), "[1, 3]")
    end

    feature "a match in a later generator's enumerable doesn't reach later qualifiers", %{
      session: session
    } do
      session
      |> visit(ComprehensionPage)
      |> click(button("Later generator with matching source"))
      |> assert_text(css("#result"), "[{1, 5}]")
    end

    feature "a match left pending before the comprehension doesn't drop items", %{
      session: session
    } do
      session
      |> visit(ComprehensionPage)
      |> click(button("Pending match before comprehension"))
      |> assert_text(css("#result"), "{{1, [1, 3]}, 1}")
    end
  end

  describe "bitstring generator" do
    feature "iterates in pattern-sized steps", %{session: session} do
      session
      |> visit(ComprehensionPage)
      |> click(button("Basic bitstring generator"))
      |> assert_text(css("#result"), "[5, 6, 7]")
    end

    feature "binds multiple segments per step", %{session: session} do
      session
      |> visit(ComprehensionPage)
      |> click(button("Bitstring generator with multi-segment pattern"))
      |> assert_text(css("#result"), "[{1, 2}, {3, 4}]")
    end

    feature "skips an element that doesn't match its pattern", %{session: session} do
      session
      |> visit(ComprehensionPage)
      |> click(button("Bitstring generator with non-matching element"))
      |> assert_text(css("#result"), "[5, 7]")
    end

    feature "discards leftover bits that don't fill the pattern", %{session: session} do
      session
      |> visit(ComprehensionPage)
      |> click(button("Bitstring generator with leftover bits"))
      |> assert_text(css("#result"), "[1, 2]")
    end

    feature "composes with filters", %{session: session} do
      session
      |> visit(ComprehensionPage)
      |> click(button("Bitstring generator with filter"))
      |> assert_text(css("#result"), "[1, 3]")
    end

    feature "a match in the source doesn't drop items", %{session: session} do
      session
      |> visit(ComprehensionPage)
      |> click(button("Bitstring generator with matching source"))
      |> assert_text(css("#result"), "[1, 2]")
    end
  end

  # A generator's guards don't follow the rule of clause guards: a raise or a non-boolean
  # value reaches the caller instead of skipping the item.
  describe "guards" do
    feature "errors raised inside generators are not caught", %{session: session} do
      assert_client_error session,
                          ArgumentError,
                          "errors were found at the given arguments:\n\n  * 1st argument: not a nonempty list\n",
                          fn ->
                            session
                            |> visit(ComprehensionPage)
                            |> click(button("Generator with raising guard"))
                          end
    end

    feature "raises BadMapError when a guard reads a field of nil", %{session: session} do
      assert_client_error session,
                          BadMapError,
                          "expected a map, got:\n\n    nil\n",
                          fn ->
                            session
                            |> visit(ComprehensionPage)
                            |> click(button("Generator with guard reading a field of nil"))
                          end
    end

    feature "raises CaseClauseError when a single guard is not a boolean", %{session: session} do
      assert_client_error session,
                          CaseClauseError,
                          "no case clause matching:\n\n    nil\n",
                          fn ->
                            session
                            |> visit(ComprehensionPage)
                            |> click(button("Generator with single non-boolean guard"))
                          end
    end

    feature "raises ArgumentError when a guard followed by another one is not a boolean", %{
      session: session
    } do
      assert_client_error session,
                          ArgumentError,
                          "argument error: nil",
                          fn ->
                            session
                            |> visit(ComprehensionPage)
                            |> click(button("Generator with non-boolean guard before another"))
                          end
    end

    feature "raises CaseClauseError when the last of multiple guards is not a boolean", %{
      session: session
    } do
      assert_client_error session,
                          CaseClauseError,
                          "no case clause matching:\n\n    nil\n",
                          fn ->
                            session
                            |> visit(ComprehensionPage)
                            |> click(button("Generator with non-boolean last guard"))
                          end
    end

    feature "doesn't evaluate the guards after one that holds", %{session: session} do
      session
      |> visit(ComprehensionPage)
      |> click(button("Generator with holding guard before raising one"))
      |> assert_text(css("#result"), "[nil]")
    end
  end

  describe "filters" do
    feature "placed between generators prunes the branch before the next generator runs", %{
      session: session
    } do
      session
      |> visit(ComprehensionPage)
      |> click(button("Guarding filter"))
      |> assert_text(css("#result"), "[1, 2, 3]")
    end

    feature "binds variables that later filters and the mapper can use", %{session: session} do
      session
      |> visit(ComprehensionPage)
      |> click(button("Binding filter"))
      |> assert_text(css("#result"), "[{1, 2}]")
    end

    feature "binds variables that a later generator can use", %{session: session} do
      session
      |> visit(ComprehensionPage)
      |> click(button("Generator after binding filter"))
      |> assert_text(css("#result"), "[1, 2]")
    end

    feature "a variable a filter binds shadows the outer one only inside the comprehension", %{
      session: session
    } do
      session
      |> visit(ComprehensionPage)
      |> click(button("Shadowing binding filter"))
      |> assert_text(css("#result"), "{[2, 4], 100}")
    end
  end

  describe "unique" do
    # The expected text is a literal rather than inspect/1, because the page renders with
    # Hologram.Commons.KernelUtils.inspect/1, which sorts map keys, while Kernel.inspect/1
    # prints them in the VM's per-boot order. Building the expectation with inspect/1 here
    # would pass or fail depending on the boot.
    feature "keeps a map and its subset, which are distinct items", %{session: session} do
      session
      |> visit(ComprehensionPage)
      |> click(button("Unique with a map and its subset"))
      |> assert_text(css("#result"), ~s([%{a: 1, b: 2}, %{a: 1}]))
    end
  end

  describe "mapper" do
    feature "can access variables bound in the into: option", %{session: session} do
      session
      |> visit(ComprehensionPage)
      |> click(button("Match in into option"))
      |> assert_text(css("#result"), "[{1, []}, {2, []}]")
    end
  end

  describe "reducer" do
    feature "accumulates over a single enumerable generator", %{session: session} do
      session
      |> visit(ComprehensionPage)
      |> click(button("Reducer with single generator"))
      |> assert_text(css("#result"), "6")
    end

    feature "accumulates over a bitstring generator", %{session: session} do
      session
      |> visit(ComprehensionPage)
      |> click(button("Reducer with bitstring generator"))
      |> assert_text(css("#result"), "9")
    end

    feature "accumulates over multiple enumerable generators", %{session: session} do
      session
      |> visit(ComprehensionPage)
      |> click(button("Reducer with multiple generators"))
      |> assert_text(css("#result"), "90")
    end

    feature "skips an element that doesn't match its pattern", %{session: session} do
      session
      |> visit(ComprehensionPage)
      |> click(button("Reducer with non-matching bitstring element"))
      |> assert_text(css("#result"), "[7, 5]")
    end

    feature "returns the initial value when the enumerable generator is empty", %{
      session: session
    } do
      session
      |> visit(ComprehensionPage)
      |> click(button("Reducer with empty generator"))
      |> assert_text(css("#result"), "100")
    end

    feature "returns the initial value when filters reject all items", %{session: session} do
      session
      |> visit(ComprehensionPage)
      |> click(button("Reducer with all-rejecting filter"))
      |> assert_text(css("#result"), "200")
    end

    feature "filters limit which items update the accumulator", %{session: session} do
      session
      |> visit(ComprehensionPage)
      |> click(button("Reducer with selective filter"))
      |> assert_text(css("#result"), "306")
    end

    feature "filters bind variables that later filters and the reducer clauses can use", %{
      session: session
    } do
      session
      |> visit(ComprehensionPage)
      |> click(button("Reducer with binding filter"))
      |> assert_text(css("#result"), "2")
    end

    feature "dispatches to the clause matching the accumulator", %{session: session} do
      session
      |> visit(ComprehensionPage)
      |> click(button("Reducer with clause dispatch"))
      |> assert_text(css("#result"), "123")
    end

    feature "dispatches to the clause whose guards pass", %{session: session} do
      session
      |> visit(ComprehensionPage)
      |> click(button("Reducer with guard dispatch"))
      |> assert_text(css("#result"), "33")
    end

    feature "moves on to the next clause when a guard raises", %{session: session} do
      session
      |> visit(ComprehensionPage)
      |> click(button("Reducer with raising guard"))
      |> assert_text(css("#result"), "[2, 1]")
    end

    feature "reducer clauses can access variables from comprehension outer scope", %{
      session: session
    } do
      session
      |> visit(ComprehensionPage)
      |> click(button("Reducer with outer scope access"))
      |> assert_text(css("#result"), "32")
    end

    feature "reducer clauses can access variables bound in the reduce: option", %{
      session: session
    } do
      session
      |> visit(ComprehensionPage)
      |> click(button("Match in reduce option"))
      |> assert_text(css("#result"), "3")
    end

    feature "raises CaseClauseError when no clause matches the accumulator", %{session: session} do
      assert_client_error session,
                          CaseClauseError,
                          "no case clause matching:\n\n    0\n",
                          fn ->
                            session
                            |> visit(ComprehensionPage)
                            |> click(button("Reducer with unmatched accumulator"))
                          end
    end

    # TODO: expect the BEAM form, %HologramFeatureTests.StructFixture1{name: "acc", value: 6},
    # once struct inspect is implemented (see the "TODO: inspect structs" note on
    # Interpreter.#inspectMap/2 in assets/js/interpreter.mjs). Both sides render structs as
    # plain maps for now - the page inspects with Hologram.Commons.KernelUtils.inspect/1,
    # which mirrors the client, so server and client agree on this text.
    feature "matches a struct pattern accumulator", %{session: session} do
      session
      |> visit(ComprehensionPage)
      |> click(button("Reducer with struct accumulator"))
      |> assert_text(
        css("#result"),
        ~s(%{__struct__: HologramFeatureTests.StructFixture1, name: "acc", value: 6})
      )
    end
  end
end
