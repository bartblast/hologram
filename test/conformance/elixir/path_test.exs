defmodule Hologram.Conformance.Elixir.PathTest do
  use Hologram.Test.StdlibCase, async: false

  @failing [
    {"expects the current directory to have a parent, and the client starts in the root directory",
     [:"test relative_to_cwd/2"]},
    {"create directories, which the client can't do yet (#3180)",
     [
       :"test wildcard with UTF-8",
       :"test wildcard/2",
       :"test wildcard/2 follows .."
     ]}
  ]

  # The test file of Elixir 1.19 doesn't have this test.
  @failing_since_1_20 [
    {"creates a directory, which the client can't do yet (#3180)",
     [:"test relative_to_cwd/2 returns a binary even when cwd cannot be retrieved"]}
  ]

  test "path_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "path_test"}, tmp_dir,
      failing: @failing ++ from_elixir("1.20.0", @failing_since_1_20)
    )
  end
end
