defmodule Hologram.Conformance.ERTS.SmallSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "small_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "small_SUITE"}, tmp_dir,
      failing: [
        {"compiles code at runtime, and the client doesn't have the compiler",
         [
           :addition,
           :division,
           :mul_add,
           :multiplication,
           :negation,
           :subtraction,
           :test_bitwise,
           :test_bsl,
           :test_bsr
         ]}
      ]
    )
  end
end
