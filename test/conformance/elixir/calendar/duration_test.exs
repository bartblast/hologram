defmodule Hologram.Conformance.Elixir.Calendar.DurationTest do
  use Hologram.Test.StdlibCase, async: false

  test "calendar/duration_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "calendar/duration_test"}, tmp_dir, [])
  end
end
