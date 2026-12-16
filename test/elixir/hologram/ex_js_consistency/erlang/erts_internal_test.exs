defmodule Hologram.ExJsConsistency.Erlang.ErtsInternalTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/erlang/erts_internal_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  @moduletag :consistency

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

  describe "perf_counter_unit/0" do
    test "returns nanoseconds" do
      assert :erts_internal.perf_counter_unit() == 1_000_000_000
    end
  end

  describe "time_unit/0" do
    test "returns nanoseconds" do
      assert :erts_internal.time_unit() == 1_000_000_000
    end
  end
end
