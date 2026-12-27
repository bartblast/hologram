defmodule Hologram.Conformance.Elixir.Kernel.DefaultsTest do
  use Hologram.Test.StdlibCase, async: false

  test "kernel/defaults_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/defaults_test"}, tmp_dir,
      failing: [
        {"capture IO, which starts a process, and the client can't do that yet (#2304), and past " <>
           "that define modules, which it can't do yet either (#2318)",
         [
           :"test errors on accessing variable from default block",
           :"test errors on conflicting defaults",
           :"test errors on multiple defaults"
         ]}
      ]
    )
  end
end
