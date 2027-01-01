defmodule Hologram.Conformance.OTP.ArraySuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "array_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "array_SUITE"}, tmp_dir,
      # OTP 28 has no property tests in this suite.
      called: from_otp(29, [:array_prop, :proper]),
      case_timeout: 50_000,
      failing:
        from_otp(29, [
          {"opens the module's BEAM file to read its docs, which the client can't do yet (#3184), " <>
             "and past that needs the file, which the browser doesn't have", [:doctests]}
        ]),
      not_run:
        from_otp(29, [
          {"skips itself without QuickCheck, since PropEr can't run its model", [:array_eqc_test]}
        ]),
      own_process: true
    )
  end
end
