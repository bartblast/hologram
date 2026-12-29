defmodule Hologram.Conformance.Elixir.Calendar.TimeTest do
  use Hologram.Test.StdlibCase, async: false

  test "calendar/time_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "calendar/time_test"}, tmp_dir,
      # Time calls the functions of a time's calendar, like Calendar.Holocene, on a module held in a
      # variable, and a page doesn't bundle those on its own yet (#1305).
      called: [Calendar.Holocene, FakeCalendar],
      failing: [
        {"the client doesn't print structs through their own Inspect implementation yet (#2972)",
         [:"test inspect/1"]},
        {"evaluates code, which the client can't do yet (#2330)", [:"test sigil_T"]}
      ]
    )
  end
end
