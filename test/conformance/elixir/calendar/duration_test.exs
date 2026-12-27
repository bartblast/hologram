defmodule Hologram.Conformance.Elixir.Calendar.DurationTest do
  use Hologram.Test.StdlibCase, async: false

  test "calendar/duration_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "calendar/duration_test"}, tmp_dir,
      failing: [
        {"the client doesn't print structs through their own Inspect implementation yet (#2972)",
         [:"test inspect/1"]}
      ]
    )
  end
end
