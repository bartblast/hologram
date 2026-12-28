defmodule Hologram.ExJsConsistency.Elixir.Module.ParallelCheckerTest do
  @moduledoc """
  IMPORTANT!
  Each Elixir consistency test has a related JavaScript test in test/javascript/elixir/module/parallel_checker_test.mjs
  Always update both together.
  """

  use Hologram.Test.BasicCase, async: true

  alias Module.ParallelChecker

  @moduletag :consistency

  describe "verify/1" do
    test "returns the result of the function" do
      assert ParallelChecker.verify(fn -> {1, [], nil} end) == {1, [], nil}
    end

    test "raises what the function raises" do
      assert_error ArgumentError, "my message", fn ->
        ParallelChecker.verify(fn -> raise ArgumentError, "my message" end)
      end
    end

    test "passes on a thrown value" do
      assert catch_throw(ParallelChecker.verify(fn -> throw(:abc) end)) == :abc
    end

    test "raises BadFunctionError if the argument is not a function" do
      assert_error BadFunctionError, "expected a function, got: :abc", fn ->
        :abc
        |> wrap_term()
        |> ParallelChecker.verify()
      end
    end
  end
end
