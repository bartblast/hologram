defmodule Hologram.Conformance.OTP.MathSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "math_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "math_SUITE"}, tmp_dir,
      # error_info calls the functions of math by a module name known only at run time.
      called: [:math],
      failing: [
        {"opens the module's BEAM file to read its docs, which the client can't do yet (#3184), " <>
           "and past that needs the file, which the browser doesn't have", [:doctests]}
      ]
    )
  end
end
