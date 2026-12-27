defmodule Hologram.Conformance.Elixir.Calendar.DateRangeTest do
  use Hologram.Test.StdlibCase, async: false

  test "calendar/date_range_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "calendar/date_range_test"}, tmp_dir,
      # Date calls the calendar of a date, like Calendar.Holocene, by a name known only at run time,
      # which a page doesn't bundle on its own yet (#1288).
      called: [Calendar.Holocene]
    )
  end
end
