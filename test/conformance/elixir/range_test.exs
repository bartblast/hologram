defmodule Hologram.Conformance.Elixir.RangeTest do
  use Hologram.Test.StdlibCase, async: false

  test "range_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "range_test"}, tmp_dir,
      failing: [
        {"the client shows 3..1//-1 as 3..1 (#2381)", [:"test inspect"]},
        {"capture IO, which starts a process, and the client can't do that yet (#2304)",
         [:"test new", :"test old ranges enum", :"test old ranges string"]}
      ]
    )
  end
end
