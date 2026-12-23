defmodule Hologram.Conformance.OTP.ArraySuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "array_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "array_SUITE"}, tmp_dir,
      failing:
        [
          {"overflows the browser's stack until compiled code can pause (#2304)",
           [:from_orddict_test]}
        ] ++
          from_otp(29, [
            {"asks the code server, which the client doesn't have (#2318), for the module's docs, " <>
               "and past that needs its BEAM file, which the browser doesn't have", [:doctests]}
          ])
    )
  end
end
