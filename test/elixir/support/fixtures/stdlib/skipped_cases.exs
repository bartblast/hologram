# Not named *_test.exs, so that mix test doesn't run it.

# The test_helper.exs beside this file excludes :left_out and includes :brought_back.

defmodule Hologram.Test.Fixtures.Stdlib.SkippedCases do
  use ExUnit.Case, async: true

  test "not tagged" do
    assert true
  end

  @tag :skip
  test "skipped" do
    flunk("the test ran")
  end

  @tag skip: "my reason"
  test "skipped with a reason" do
    flunk("the test ran")
  end

  @tag :left_out
  test "left out" do
    flunk("the test ran")
  end

  @tag :left_out
  @tag :brought_back
  test "brought back" do
    assert true
  end

  @tag :left_out
  @tag :brought_back
  @tag :skip
  test "brought back, but skipped" do
    flunk("the test ran")
  end
end

defmodule Hologram.Test.Fixtures.Stdlib.SkippedModule do
  use ExUnit.Case, async: true

  @moduletag :skip

  setup_all do
    raise ArgumentError, "my message"
  end

  test "in a skipped module" do
    flunk("the test ran")
  end
end
