defmodule Hologram.Conformance.OTP.MathSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "math_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "math_SUITE"}, tmp_dir,
      # error_info calls the functions of math by a module name known only at run time.
      called: [:math],
      not_run: [
        {"passes without checking anything, since the docs to test are in the module's BEAM file, which " <>
           "the browser doesn't have, and the suite ignores the error for that", [:doctests]}
      ]
    )
  end
end
