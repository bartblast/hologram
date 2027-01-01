defmodule Hologram.Conformance.Elixir.StreamTest do
  use Hologram.Test.StdlibCase, async: false

  test "stream_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "stream_test"}, tmp_dir,
      failing: [
        {"reads how long assert_receive waits from ExUnit's application env, which the " <>
           "page doesn't have", [:"test drop/2 with negative count stream entries"]}
      ]
    )
  end
end
