defmodule Hologram.Conformance.Elixir.EnumTest do
  use Hologram.Test.StdlibCase, async: false

  @failing [
    {"captures IO, which reads the group leader with process_info/2, and the client can't " <>
       "do that yet (#2312)", [:"test take/2 with side effects"]},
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
