defmodule Hologram.Conformance.Elixir.Kernel.ComprehensionTest do
  use Hologram.Test.StdlibCase, async: false

  test "kernel/comprehension_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/comprehension_test"}, tmp_dir,
      failing: [
        {"call ExUnit's capture server, which the page doesn't start",
         [
           :"test for comprehensions with unique option where value is assigned to _",
           :"test for comprehensions with unique option where value is not used"
         ]}
      ]
    )
  end
end
