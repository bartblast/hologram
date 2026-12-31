defmodule Hologram.Conformance.ERTS.BigSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "big_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "big_SUITE"}, tmp_dir,
      # big_float_3, which is new in OTP 29, converts 50,200 random integers, which takes longer than
      # the default limit.
      case_timeout: 60_000,
      failing: [
        {"compiles code at runtime, and the client doesn't have the compiler", [:big_literals]},
        {"open files of the suite, which the client can't do yet (#3184), and past that need " <>
           "the files, which the page doesn't have",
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
      ]
    )
  end
end
