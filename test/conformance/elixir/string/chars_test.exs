defmodule Hologram.Conformance.Elixir.String.CharsTest do
  use Hologram.Test.StdlibCase, async: false

  test "string/chars_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "string/chars_test"}, tmp_dir,
      failing: [
        {"needs a port, and the client has none", [:"test port"]},
        {"the client doesn't print structs through their own Inspect implementation yet (#2972)",
         [:"test user-defined struct"]}
      ]
    )
  end
end
