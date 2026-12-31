defmodule Hologram.Conformance.OTP.Base64SuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "base64_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "base64_SUITE"}, tmp_dir,
      # roundtrip_1, roundtrip_2 and roundtrip_4 run for seconds before they overflow the stack, which
      # leaves the default limit little margin on CI.
      case_timeout: 30_000,
      failing:
        from_otp(29, [
          {"opens the module's BEAM file to read its docs, which the client can't do yet (#3184), " <>
             "and past that needs the file, which the browser doesn't have", [:doctests]}
        ])
    )
  end
end
