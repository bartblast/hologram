defmodule Hologram.Conformance.OTP.UriStringPropertyTestSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "uri_string_property_test_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "uri_string_property_test_SUITE"}, tmp_dir,
      called: [:proper],
      case_timeout: 50_000,
      own_process: true
    )
  end
end
