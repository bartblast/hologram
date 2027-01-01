defmodule Hologram.Conformance.OTP.EtsPropertyTestSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "ets_property_test_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "ets_property_test_SUITE"}, tmp_dir,
      called: [:ets_prop, :proper],
      case_timeout: 50_000,
      failing:
        before_otp(29, [
          {"draw from an Erlang type, which PropEr reads from the module's BEAM file, which the " <>
             "browser doesn't have", [:first_case, :last_case, :next_case, :prev_case]}
        ])
    )
  end
end
