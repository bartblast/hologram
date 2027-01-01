defmodule Hologram.Conformance.Elixir.Kernel.AliasTest do
  use Hologram.Test.StdlibCase, async: false

  test "kernel/alias_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/alias_test"}, tmp_dir,
      failing: [
        {"defines a module, which the client can't do yet (#3287)", [:"test aliases nesting"]}
      ]
    )
  end
end
