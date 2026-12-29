defmodule Hologram.Conformance.OTP.RandSuiteTest do
  use Hologram.Test.StdlibCase, async: false, ci_job: :slow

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
          {"asks the code server, which the client doesn't have (#2318), for the module's docs, " <>
             "and past that needs its BEAM file, which the browser doesn't have", [:doctests]},
          {"waits for a message, which a case can't do until it runs in its own process (#2996)",
           [:measure]}
        ] ++
          from_otp(29, [
            {"expects a draw without a seed to store one, which the client's port of rand:uniform/0 " <>
               "doesn't do by design", [:seed]},
            {"waits for a message, which a case can't do until it runs in its own process (#2996)",
             [:measure_shuffle]}
          ])
    )
  end
end
