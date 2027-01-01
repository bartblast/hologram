defmodule Hologram.Conformance.Elixir.PortTest do
  use Hologram.Test.StdlibCase, async: false

  test "port_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "port_test"}, tmp_dir,
      failing: [
        {"opens a UDP socket, which a browser doesn't have",
         [:"test info/1,2 with registered name"]}
      ]
    )
  end
end
