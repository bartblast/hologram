defmodule Hologram.Conformance.Elixir.EnumTest do
  use Hologram.Test.StdlibCase, async: false

  @failing [
    {"their helper receives messages, which needs pausable execution (#2304)",
     [
       :"test max/3",
       :"test max_by/4",
       :"test min/3",
       :"test min_by/4",
       :"test min_max/2",
       :"test min_max_by/3",
       :"test min_max_by/4"
     ]},
    {"captures IO, which starts a process, and the client can't do that yet (#2304)",
     [:"test take/2 with side effects"]},
    {"needs a temporary directory, and the client has no files yet (#1532)",
     [:"test take/2 does not consume next without a need"]},
    {"the client shows 1..3//-2 as 1..3 (#2381)", [{EnumTest.Range, :"test slice/2"}]}
  ]

  # The test file of Elixir 1.19 doesn't have this test.
  @failing_since_1_20 [
    {"its helper receives messages, which needs pausable execution (#2304)", [:"test min_max/3"]}
  ]

  test "enum_test.exs", %{tmp_dir: tmp_dir} do
    since_1_20 =
      if Version.match?(System.version(), ">= 1.20.0"), do: @failing_since_1_20, else: []

    assert_suite_passes({:elixir, "enum_test"}, tmp_dir,
      # Tests that sort by a module, like Enum.sort(dates, Date), call Date.compare/2 by a name known
      # only at run time, which a page doesn't bundle on its own yet (#1288).
      called: [Date],
      failing: @failing ++ since_1_20
    )
  end
end
