defmodule Hologram.Conformance.OTP.ArraySuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "array_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "array_SUITE"}, tmp_dir,
      # OTP 28 has no property tests in this suite.
      called: from_otp(29, [:array_prop, :proper]),
      case_timeout: 50_000,
      not_run:
        from_otp(29, [
          {"skips itself without QuickCheck, since PropEr can't run its model",
           [:array_eqc_test]},
          {"passes without checking anything, since the docs to test are in the module's BEAM file, which " <>
             "the browser doesn't have, and the suite ignores the error for that", [:doctests]}
        ])
    )
  end
end
