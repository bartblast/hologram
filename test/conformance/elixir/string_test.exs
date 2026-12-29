defmodule Hologram.Conformance.Elixir.StringTest do
  use Hologram.Test.StdlibCase, async: false

  test "string_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "string_test"}, tmp_dir,
      failing: [
        {"calls ExUnit's capture server, which the page doesn't start", [:"test slice/2"]}
      ]
    )
  end
end
