defmodule Hologram.Conformance.Elixir.AccessTest do
  use Hologram.Test.StdlibCase, async: false

  test "access_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "access_test"}, tmp_dir,
      failing: [
        {"defines a module, which the client can't do yet (#3287)", [:"test for struct"]}
      ]
    )
  end
end
