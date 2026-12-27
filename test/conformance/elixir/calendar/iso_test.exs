defmodule Hologram.Conformance.Elixir.Calendar.ISOTest do
  use Hologram.Test.StdlibCase, async: false

  test "calendar/iso_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "calendar/iso_test"}, tmp_dir, [])
  end
end
