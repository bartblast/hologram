defmodule Hologram.Conformance.Elixir.ListTest do
  use Hologram.Test.StdlibCase, async: false

  test "list_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "list_test"}, tmp_dir,
      # A doctest that sorts by Date calls Date.compare/2 by a name known only at run time, which a page
      # doesn't bundle on its own yet (#1288).
      called: [Date],
      failing: [
        {"the client doesn't support the :charlists option of inspect yet (#2976)",
         [:"doctest module List (10)"]},
        {"evaluates code, which the client can't do yet (#2330)", [:"test optional comma"]},
        {"their message shows a long list cut at the default :limit of inspect, which the client " <>
           "doesn't support yet (#1055)", [:"test to_charlist/1", :"test to_string/1"]}
      ]
    )
  end
end
