defmodule Hologram.Conformance.ERTS.BigSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "big_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "big_SUITE"}, tmp_dir,
      failing:
        [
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
          {"reads its own reductions (#2311), which needs code that can pause (#2304)",
           [:reductions]},
          {"spawns a process, which the client can't do yet (#2304)", [:t_div]}
        ] ++
          from_otp(29, [
            {"overflows the browser's stack until compiled code can pause (#2304)",
             [:big_float_3]}
          ])
    )
  end
end
