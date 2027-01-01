defmodule Hologram.Conformance.OTP.SetsPropertyTestSuiteTest do
  use Hologram.Test.StdlibCase, async: false, ci_job: :slow_2

  test "sets_property_test_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "sets_property_test_SUITE"}, tmp_dir,
      # sets_prop calls the three modules of sets by a name known only at run time.
      called: [:gb_sets, :ordsets, :proper, :sets, :sets_prop],
      case_timeout: 50_000,
      own_process: true
    )
  end
end
