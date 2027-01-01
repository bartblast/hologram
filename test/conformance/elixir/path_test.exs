defmodule Hologram.Conformance.Elixir.PathTest do
  use Hologram.Test.StdlibCase, async: false

  @failing [
    {"touches a file, which the client can't do yet (#3291)", [:"test wildcard/2 follows .."]}
  ]

  # The test file of Elixir 1.19 doesn't have this test.
  @failing_since_1_20 [
    {"expects no working directory once its folder is deleted, but the " <>
       "client always gives one",
     [:"test relative_to_cwd/2 returns a binary even when cwd cannot be retrieved"]}
  ]

  test "path_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "path_test"}, tmp_dir,
      failing: @failing ++ from_elixir("1.20.0", @failing_since_1_20)
    )
  end
end
