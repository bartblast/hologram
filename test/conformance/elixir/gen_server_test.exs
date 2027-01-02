defmodule Hologram.Conformance.Elixir.GenServerTest do
  use Hologram.Test.StdlibCase, async: false

  test "gen_server_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "gen_server_test"}, tmp_dir,
      failing: [
        {"defines a module, which the client can't do yet (#3287)",
         [:"test generates child_spec/1"]}
      ]
    )
  end
end
