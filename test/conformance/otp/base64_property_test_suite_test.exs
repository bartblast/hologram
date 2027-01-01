defmodule Hologram.Conformance.OTP.Base64PropertyTestSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "base64_property_test_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "base64_property_test_SUITE"}, tmp_dir,
      called: [:base64_prop, :proper],
      case_timeout: 50_000,
      own_process: true
    )
  end
end
