defmodule Hologram.Conformance.OTP.QueuePropertyTestSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "queue_property_test_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "queue_property_test_SUITE"}, tmp_dir,
      called: [:proper, :queue_prop],
      case_timeout: 50_000,
      own_process: true
    )
  end
end
