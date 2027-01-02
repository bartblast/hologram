defmodule Hologram.Conformance.OTP.BinaryModuleSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  # A case that hangs runs again in a new browser, so it takes twice its case_timeout. Without room
  # for that, the test would time out before it can name the case.
  @tag timeout: 1_500_000
  test "binary_module_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "binary_module_SUITE"}, tmp_dir,
      # interesting calls the functions of binary and of binref, the suite's own version of them, by a
      # module name known only at run time.
      called: [:binary, :binref],
      # bin_to_list and the random_ref cases compare the results of binary and binref thousands of
      # times each, which takes up to 45 seconds. copy kills 1,000 processes that copy binaries, which
      # takes 2 minutes. Both take longer on CI.
      case_timeout: 400_000,
      failing: [
        {"expects a part of a binary that starts or ends inside a byte to keep the whole binary in " <>
           "memory, and the client keeps a copy of the part once its bytes are read",
         [:referenced]}
      ],
      not_run: [
        {"passes without checking anything, since the docs to test are in the module's BEAM file, which " <>
           "the browser doesn't have, and the suite ignores the error for that", [:doctests]}
      ]
    )
  end
end
