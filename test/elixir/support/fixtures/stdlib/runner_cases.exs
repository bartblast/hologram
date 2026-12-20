# Not named *_test.exs, so that mix test doesn't run it.

defmodule Hologram.Test.Fixtures.Stdlib.RunnerCases do
  use ExUnit.Case, async: true

  test "calls a hand-ported function" do
    assert String.upcase("abc") == "ABC"
  end

  test "fails an assertion" do
    assert String.upcase("abc") == "abc"
  end

  test "raises" do
    raise ArgumentError, "my message"
  end

  # Only a Common Test case is skipped this way.
  test "returns a skip tuple" do
    {:skip, "returned"}
  end
end
