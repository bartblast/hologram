defmodule Hologram.Conformance.Elixir.URITest do
  use Hologram.Test.StdlibCase, async: false

  test "uri_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "uri_test"}, tmp_dir,
      failing: [
        {"calls the :elixir_config process and waits for its answer, which a case can't do " <>
           "until it runs in its own process (#2996)", [:"test default_port/1,2"]}
      ]
    )
  end
end
