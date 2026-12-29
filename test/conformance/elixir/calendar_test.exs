defmodule Hologram.Conformance.Elixir.CalendarTest do
  use Hologram.Test.StdlibCase, async: false

  test "calendar_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "calendar_test"}, tmp_dir, [])
  end
end
