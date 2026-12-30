defmodule Hologram.Conformance.OTP.BinaryModuleSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  # A case that hangs runs again in a new browser, so it takes twice its case_timeout. Without room
  # for that, the test would time out before it can name the case.
  @tag timeout: 1_200_000
  test "binary_module_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "binary_module_SUITE"}, tmp_dir,
      # interesting calls the functions of binary and of binref, the suite's own version of them, by a
      # module name known only at run time.
      called: [:binary, :binref],
      # bin_to_list and the random_ref cases compare the results of binary and binref thousands of
      # times each, which takes up to 45 seconds, and longer on CI.
      case_timeout: 180_000,
      failing: [
        {"asks the code server, which the client doesn't have (#2318), for the module's docs, " <>
           "and past that needs its BEAM file, which the browser doesn't have", [:doctests]},
        {"expects a part of a binary that starts or ends inside a byte to keep the whole binary in " <>
           "memory, and the client keeps a copy of the part once its bytes are read",
         [:referenced]},
        {"waits for a message, which a case can't do until it runs in its own process (#2996)",
         [:copy]},
        {"uses up reductions with bump_reductions/1, which the client doesn't have yet (#2311)",
         [:longest_common_trap]}
      ]
    )
  end
end
