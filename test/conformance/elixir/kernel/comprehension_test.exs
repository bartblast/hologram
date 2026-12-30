defmodule Hologram.Conformance.Elixir.Kernel.ComprehensionTest do
  use Hologram.Test.StdlibCase, async: false

  test "kernel/comprehension_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/comprehension_test"}, tmp_dir,
      failing: [
        {"capture IO, which reads the group leader with process_info/2, and the client can't " <>
           "do that yet (#2312)",
         [
           :"test binary for comprehensions where value is not used",
           :"test for comprehensions where value is not used",
           :"test list for comprehensions where value is not used"
         ]},
        {"call ExUnit's capture server, which the page doesn't start, and past that read " <>
           "the group leader with process_info/2, which the client can't do yet (#2312)",
         [
           :"test for comprehensions with unique option where value is assigned to _",
           :"test for comprehensions with unique option where value is not used"
         ]}
      ]
    )
  end
end
