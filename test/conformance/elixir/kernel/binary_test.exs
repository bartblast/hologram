defmodule Hologram.Conformance.Elixir.Kernel.BinaryTest do
  use Hologram.Test.StdlibCase, async: false

  test "kernel/binary_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/binary_test"}, tmp_dir,
      failing: [
        {"call ExUnit's capture server, which the page doesn't start",
         [
           :"test bitsyntax macro is expanded with a warning",
           :"test bitsyntax with extra parentheses warns"
         ]},
        {"calls ExUnit's capture server, which the page doesn't start, and past that " <>
           "evaluates code that defines a module (#2318), which the client can't do yet",
         [:"test literal errors"]}
      ]
    )
  end
end
