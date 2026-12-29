defmodule Hologram.Conformance.ERTS.BigSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "big_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "big_SUITE"}, tmp_dir,
      failing: [
        {"compiles code at runtime, and the client doesn't have the compiler", [:big_literals]},
        {"reads files, which the client can't do yet (#1532)",
         [
           :borders,
           :eq_28,
           :eq_32,
           :eq_big,
           :eq_big_mul_div,
           :eq_big_rem,
           :eq_math,
           :karatsuba,
           :negative
         ]},
        {"reads its own reductions, which the client doesn't count yet (#2311)", [:reductions]},
        {"waits for a message, which a case can't do until it runs in its own process (#2996)",
         [:t_div]}
      ],
      not_run:
        from_otp(29, [
          {"converts 50,200 random integers, which takes longer than a case may run",
           [:big_float_3]}
        ])
    )
  end
end
