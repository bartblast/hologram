defmodule Hologram.Conformance.OTP.ListsPropertyTestSuiteTest do
  use Hologram.Test.StdlibCase, async: false, ci_job: :slow_2

  # All the cases together take several minutes, and about 9 on CI.
  @tag timeout: 1_200_000
  test "lists_property_test_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "lists_property_test_SUITE"}, tmp_dir,
      called: [:lists_prop, :proper],
      case_timeout: 50_000,
      own_process: true
    )
  end
end
