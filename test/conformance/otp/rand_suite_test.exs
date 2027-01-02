defmodule Hologram.Conformance.OTP.RandSuiteTest do
  use Hologram.Test.StdlibCase, async: false, ci_job: :slow_1

  # A case that hangs runs again in a new browser, so it takes twice its case_timeout. Without room
  # for that, the test would time out before it can name the case.
  @tag timeout: 1_200_000
  test "rand_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "rand_SUITE"}, tmp_dir,
      # The basic_stats cases draw a million numbers or more with each generator, and on OTP 29
      # shuffle_reference shuffles a list of a million items with each one. That takes up to a minute,
      # and longer on CI.
      case_timeout: 180_000,
      failing:
        [
          {"calls :crypto.strong_rand_range_nif/1, which the client doesn't have", [:measure]}
        ] ++
          from_otp(29, [
            {"expects a draw without a seed to store one, which the client's port of rand:uniform/0 " <>
               "doesn't do by design", [:seed]},
            {"calls :crypto.strong_rand_range_nif/1, which the client doesn't have",
             [:measure_shuffle]}
          ]),
      not_run: [
        {"passes without checking anything, since the docs to test are in the module's BEAM file, which " <>
           "the browser doesn't have, and the suite ignores the error for that", [:doctests]}
      ]
    )
  end
end
