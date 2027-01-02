defmodule Hologram.Conformance.OTP.Base64SuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "base64_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "base64_SUITE"}, tmp_dir,
      # roundtrip_1, roundtrip_2 and roundtrip_4 run for seconds before they overflow the stack, which
      # leaves the default limit little margin on CI.
      case_timeout: 30_000,
      not_run:
        from_otp(29, [
          {"passes without checking anything, since the docs to test are in the module's BEAM file, which " <>
             "the browser doesn't have, and the suite ignores the error for that", [:doctests]}
        ])
    )
  end
end
