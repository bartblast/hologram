defmodule Hologram.Conformance.OTP.ListsSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "lists_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "lists_SUITE"}, tmp_dir,
      # subtract works on lists of 262,144 items, which takes longer than the default limit.
      case_timeout: 50_000,
      failing: [
        {"overflows the browser's stack until compiled code can pause (#2304)",
         [
           :keysort_1,
           :sort_1,
           :sort_2,
           :ukeysort_1,
           :ukeysort_rand,
           :usort_1,
           :usort_2,
           :usort_rand
         ]},
        {"asks the BEAM for the list of its C functions, which the client doesn't have",
         [:error_info]},
        {"asks the code server, which the client doesn't have (#2318), for the module's docs, " <>
           "and past that needs its BEAM file, which the browser doesn't have", [:doctests]}
      ]
    )
  end
end
