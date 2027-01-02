defmodule Hologram.Conformance.Elixir.Kernel.DefaultsTest do
  use Hologram.Test.StdlibCase, async: false

  test "kernel/defaults_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/defaults_test"}, tmp_dir,
      failing: [
        {"define modules, which the client can't do yet (#3287)",
         [
           :"test errors on accessing variable from default block",
           :"test errors on conflicting defaults",
           :"test errors on multiple defaults"
         ]}
      ]
    )
  end
end
