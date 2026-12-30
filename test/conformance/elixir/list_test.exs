defmodule Hologram.Conformance.Elixir.ListTest do
  use Hologram.Test.StdlibCase, async: false

  test "list_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "list_test"}, tmp_dir,
      # A doctest sorts by Date, which calls Date.compare/2, and a page doesn't bundle the compare/2 of
      # a module that's only sorted by on its own yet (#3047).
      called: [Date],
      failing: [
        {"evaluates code, which the client can't do yet (#2330)", [:"test optional comma"]}
      ]
    )
  end
end
