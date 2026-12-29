defmodule Hologram.Conformance.Elixir.PathTest do
  use Hologram.Test.StdlibCase, async: false

  @failing [
    {"ask for the current directory, which the client doesn't have yet (#1532)",
     [
       :"doctest Path.safe_relative/2 (32)",
       :"doctest Path.safe_relative/2 (33)",
       :"doctest Path.safe_relative/2 (34)",
       :"doctest Path.safe_relative/2 (35)",
       :"doctest Path.safe_relative/2 (36)",
       :"test expand/1,2",
       :"test expand/1,2 with user home",
       :"test relative_to/3 (with relative paths)",
       :"test relative_to_cwd/2",
       :"test safe_relative/1"
     ]},
    {"need a temporary directory, and the client has no files yet (#1532)",
     [
       :"test wildcard with UTF-8",
       :"test wildcard/2",
       :"test wildcard/2 follows .."
     ]}
  ]

  # The test file of Elixir 1.19 doesn't have this test.
  @failing_since_1_20 [
    {"asks for the current directory, which the client doesn't have yet, and past that needs a " <>
       "temporary directory, and the client has no files yet either (#1532)",
     [:"test relative_to_cwd/2 returns a binary even when cwd cannot be retrieved"]}
  ]

  test "path_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "path_test"}, tmp_dir,
      failing: @failing ++ from_elixir("1.20.0", @failing_since_1_20)
    )
  end
end
