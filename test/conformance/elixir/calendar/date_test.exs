defmodule Hologram.Conformance.Elixir.Calendar.DateTest do
  use Hologram.Test.StdlibCase, async: false

  test "calendar/date_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "calendar/date_test"}, tmp_dir,
      # Date calls the functions of a date's calendar, like Calendar.Holocene, on a module held in a
      # variable, and a page doesn't bundle those on its own yet (#1305).
      called: [Calendar.Holocene, Calendar.ISO, FakeCalendar],
      failing: [
        {"the client doesn't print structs through their own Inspect implementation yet (#2972)",
         [:"test convert/2", :"test inspect/1"]},
        {"evaluates code, which the client can't do yet (#2330)", [:"test sigil_D"]}
      ]
    )
  end
end
