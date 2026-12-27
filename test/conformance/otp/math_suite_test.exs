defmodule Hologram.Conformance.OTP.MathSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "math_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "math_SUITE"}, tmp_dir,
      # error_info calls the functions of math by a module name known only at run time.
      called: [:math],
      failing: [
        {"asks the code server, which the client doesn't have (#2318), for the module's docs, " <>
           "and past that needs its BEAM file, which the browser doesn't have", [:doctests]}
      ]
    )
  end
end
