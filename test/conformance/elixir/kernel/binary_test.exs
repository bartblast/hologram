defmodule Hologram.Conformance.Elixir.Kernel.BinaryTest do
  use Hologram.Test.StdlibCase, async: false

  test "kernel/binary_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/binary_test"}, tmp_dir,
      failing: [
        {"capture IO, which starts a process, and the client can't do that yet (#2304), and past " <>
           "that evaluate code, which it can't do yet either (#2330)",
         [
           :"test bitsyntax macro is expanded with a warning",
           :"test bitsyntax with extra parentheses warns"
         ]},
        {"captures IO, which starts a process, and the client can't do that yet (#2304), and past " <>
           "that evaluates code (#2330) that defines a module (#2318), which it can't do yet either",
         [:"test literal errors"]},
        {"evaluates code, which the client can't do yet (#2330)",
         [:"test invalid string concatenation arguments"]}
      ]
    )
  end
end
