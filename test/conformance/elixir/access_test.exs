defmodule Hologram.Conformance.Elixir.AccessTest do
  use Hologram.Test.StdlibCase, async: false

  test "access_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "access_test"}, tmp_dir,
      failing: [
        {"defines a module, which starts a process, and the client can't do that yet (#2304), and " <>
           "past that loads the module's code, which it can't do yet either (#2318)",
         [:"test for struct"]}
      ]
    )
  end
end
