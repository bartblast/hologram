defmodule Hologram.Conformance.Elixir.URITest do
  use Hologram.Test.StdlibCase, async: false

  test "uri_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "uri_test"}, tmp_dir,
      failing: [
        {"calls the :elixir_config process, which the client doesn't have yet (#2304)",
         [:"test default_port/1,2"]}
      ]
    )
  end
end
