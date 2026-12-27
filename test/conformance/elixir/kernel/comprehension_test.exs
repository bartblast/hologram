defmodule Hologram.Conformance.Elixir.Kernel.ComprehensionTest do
  use Hologram.Test.StdlibCase, async: false

  test "kernel/comprehension_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/comprehension_test"}, tmp_dir,
      failing: [
        {"capture IO, which starts a process, and the client can't do that yet (#2304)",
         [
           :"test binary for comprehensions where value is not used",
           :"test for comprehensions where value is not used",
           :"test list for comprehensions where value is not used"
         ]},
        {"capture IO, which starts a process, and the client can't do that yet (#2304), and past " <>
           "that evaluate code, which it can't do yet either (#2330)",
         [
           :"test for comprehensions with unique option where value is assigned to _",
           :"test for comprehensions with unique option where value is not used"
         ]}
      ]
    )
  end
end
