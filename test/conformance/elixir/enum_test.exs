defmodule Hologram.Conformance.Elixir.EnumTest do
  use Hologram.Test.StdlibCase, async: false

  @failing [
    {"opens a file without the :raw mode, which the client can't do yet (#3351)",
     [:"test take/2 does not consume next without a need"]}
  ]

  test "enum_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "enum_test"}, tmp_dir,
      # Tests that sort by a module, like Enum.sort(dates, Date), call Date.compare/2, and a page
      # doesn't bundle the compare/2 of a module that's only sorted by on its own yet (#3047).
      called: [Date],
      failing: @failing
    )
  end
end
