defmodule Hologram.Conformance.Elixir.Calendar.DateRangeTest do
  use Hologram.Test.StdlibCase, async: false

  test "calendar/date_range_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "calendar/date_range_test"}, tmp_dir,
      # Date calls the functions of a date's calendar, like Calendar.Holocene, on a module held in a
      # variable, and a page doesn't bundle those on its own yet (#1305).
      called: [Calendar.Holocene]
    )
  end
end
