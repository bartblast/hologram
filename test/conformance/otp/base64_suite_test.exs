defmodule Hologram.Conformance.OTP.Base64SuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "base64_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "base64_SUITE"}, tmp_dir,
      # roundtrip_1, roundtrip_2 and roundtrip_4 run for seconds before they overflow the stack, which
      # leaves the default limit little margin on CI.
      case_timeout: 30_000,
      failing:
        [
          {"overflows the browser's stack until compiled code can pause (#2304)",
           [:big, :roundtrip_1, :roundtrip_2, :roundtrip_3, :roundtrip_4]}
        ] ++
          from_otp(29, [
            {"asks the code server, which the client doesn't have (#2318), for the module's docs, " <>
               "and past that needs its BEAM file, which the browser doesn't have", [:doctests]}
          ])
    )
  end
end
