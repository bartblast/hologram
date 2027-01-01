defmodule Hologram.Conformance.OTP.GbSetsPropertyTestSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "gb_sets_property_test_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "gb_sets_property_test_SUITE"}, tmp_dir,
      called: [:gb_sets_prop, :proper],
      case_timeout: 50_000,
      own_process: true
    )
  end
end
