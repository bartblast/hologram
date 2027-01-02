defmodule Hologram.Conformance.Elixir.Kernel.BinaryTest do
  use Hologram.Test.StdlibCase, async: false

  # In Elixir 1.19 this test defines no module.
  @failing_since_1_20 [
    {"evaluates code that defines a module, which the client can't do yet (#3287)",
     [:"test literal errors"]}
  ]

  test "kernel/binary_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/binary_test"}, tmp_dir,
      # The "bitsyntax macro is expanded with a warning" test evaluates code that calls macros of this
      # module.
      called: [Kernel.BinaryTest],
      failing: from_elixir("1.20.0", @failing_since_1_20)
    )
  end
end
