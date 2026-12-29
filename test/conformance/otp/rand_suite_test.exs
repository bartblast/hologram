defmodule Hologram.Conformance.OTP.RandSuiteTest do
  use Hologram.Test.StdlibCase, async: false, ci_job: :slow

  # A case that hangs runs again in a new browser, so it takes twice its case_timeout. Without room
  # for that, the test would time out before it can name the case.
  @tag timeout: 1_200_000
  test "rand_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "rand_SUITE"}, tmp_dir,
      # reference, and on OTP 29 interval_int too, draw numbers for about 20 seconds, and longer
      # on CI.
      case_timeout: 50_000,
      failing:
        [
          {"asks the code server, which the client doesn't have (#2318), for the module's docs, " <>
             "and past that needs its BEAM file, which the browser doesn't have", [:doctests]}
        ] ++
          from_otp(29, [
            {"expects a draw without a seed to store one, which the client's port of rand:uniform/0 " <>
               "doesn't do by design", [:seed]}
          ]),
      not_run:
        [
          {"draws a million numbers or more with each generator, which can take longer than a case may " <>
             "run on CI",
           [
             :basic_stats_bytes,
             :basic_stats_standard_normal,
             :basic_stats_uniform_1,
             :basic_stats_uniform_2
           ]},
          {"draws about 4 million numbers, which can take longer than a case may run on CI",
           [:short_jump]},
          {"is a benchmark", [:measure]}
        ] ++
          from_otp(29, [
            {"shuffles a list of 113 items 100,000 times, which can take longer than a case may run on CI",
             [:basic_stats_shuffle]},
            {"is a benchmark", [:measure_shuffle]},
            {"shuffles a list of a million items with each generator, which takes longer than " <>
               "a case may run", [:shuffle_reference]}
          ])
    )
  end
end
