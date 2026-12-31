defmodule Hologram.Conformance.OTP.ArraySuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "array_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "array_SUITE"}, tmp_dir,
      failing:
        from_otp(29, [
          {"opens the module's BEAM file to read its docs, which the client can't do yet (#3184), " <>
             "and past that needs the file, which the browser doesn't have", [:doctests]}
        ])
    )
  end
end
