defmodule Hologram.Conformance.Elixir.StringTest do
  use Hologram.Test.StdlibCase, async: false

  test "string_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "string_test"}, tmp_dir,
      failing: [
        {"captures IO, which starts a process, and the client can't do that yet (#2304)",
         [:"test slice/2"]}
      ]
    )
  end
end
