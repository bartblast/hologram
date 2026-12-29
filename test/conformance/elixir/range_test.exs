defmodule Hologram.Conformance.Elixir.RangeTest do
  use Hologram.Test.StdlibCase, async: false

  test "range_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "range_test"}, tmp_dir,
      failing: [
        {"call ExUnit's capture server, which the page doesn't start",
         [:"test new", :"test old ranges enum", :"test old ranges string"]}
      ]
    )
  end
end
