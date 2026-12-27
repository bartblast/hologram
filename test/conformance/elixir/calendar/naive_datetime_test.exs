defmodule Hologram.Conformance.Elixir.Calendar.NaiveDateTimeTest do
  use Hologram.Test.StdlibCase, async: false

  test "calendar/naive_datetime_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "calendar/naive_datetime_test"}, tmp_dir,
      # NaiveDateTime calls the calendar of a datetime, like Calendar.Holocene, by a name known
      # only at run time, which a page doesn't bundle on its own yet (#1288).
      called: [Calendar.Holocene, Calendar.ISO, FakeCalendar],
      failing: [
        {"the client doesn't print structs through their own Inspect implementation yet (#2972)",
         [:"test inspect/1"]},
        {"evaluates code, which the client can't do yet (#2330)", [:"test sigil_N"]}
      ]
    )
  end
end
