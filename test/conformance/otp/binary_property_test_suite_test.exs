defmodule Hologram.Conformance.OTP.BinaryPropertyTestSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "binary_property_test_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "binary_property_test_SUITE"}, tmp_dir,
      called: [:binary_prop, :proper],
      case_timeout: 50_000,
      own_process: true
    )
  end
end
