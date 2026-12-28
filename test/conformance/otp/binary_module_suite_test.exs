defmodule Hologram.Conformance.OTP.BinaryModuleSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "binary_module_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "binary_module_SUITE"}, tmp_dir,
      # interesting calls the functions of binary and of binref, the suite's own version of them, by a
      # module name known only at run time.
      called: [:binary, :binref],
      # random_ref_fla_comp and random_ref_sr_comp compare the results of binary and binref thousands
      # of times each, which takes about 25 seconds, and longer on CI.
      case_timeout: 50_000,
      failing: [
        {"asks for the functions the module exports with module_info/1, which the client doesn't have",
         [:error_info]},
        {"asks the code server, which the client doesn't have (#2318), for the module's docs, " <>
           "and past that needs its BEAM file, which the browser doesn't have", [:doctests]},
        {"expects a part of a binary that starts or ends inside a byte to keep the whole binary in " <>
           "memory, and the client keeps a copy of the part once its bytes are read",
         [:referenced]},
        {"waits for a message, which a case can't do until it runs in its own process (#2996)",
         [:copy]},
        {"uses up reductions with bump_reductions/1, which the client doesn't have yet (#2311)",
         [:longest_common_trap]}
      ],
      not_run: [
        {"compares thousands of random matches with the suite's own version of binary, which can " <>
           "take longer than a case may run on CI", [:random_ref_comp]}
      ]
    )
  end
end
