defmodule Hologram.Stdlib.OTP.RandSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "rand_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "rand_SUITE"}, tmp_dir,
      # reference draws numbers from every generator for about 20 seconds, and longer on CI.
      case_timeout: 50_000,
      failing:
        [
          {"calls ets:select/2, which the client doesn't have yet (#2690), and past that " <>
             "ct:timetrap/1, which the client doesn't have",
           [
             :stats_standard_normal,
             :stats_standard_normal_box_muller,
             :stats_standard_normal_box_muller_2
           ]},
          {"asks the code server, which the client doesn't have (#2318), for the module's docs, " <>
             "and past that needs its BEAM file, which the browser doesn't have", [:doctests]},
          {"needs the hashes and ciphers of :crypto, which the client doesn't have yet (#2863)",
           [:short_jump]}
        ] ++
          from_otp(29, [
            {"expects a draw without a seed to store one, which the client's port of rand:uniform/0 " <>
               "doesn't do by design", [:seed]},
            {"overflows the browser's stack until compiled code can pause (#2304)",
             [:exsp_jump_api, :exsp_next_api, :mwc59_api, :splitmix64_next_api]},
            {"overflows the browser's stack until compiled code can pause (#2304), and past that " <>
               "needs the hashes and ciphers of :crypto, which the client doesn't have yet (#2863)",
             [:interval_float, :shuffle_reference]},
            {"needs the hashes and ciphers of :crypto, which the client doesn't have yet (#2863)",
             [:bytes_count, :initial_jump, :interval_int]}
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
          {"is a benchmark", [:measure]}
        ] ++
          from_otp(29, [
            {"shuffles a list of 113 items 100,000 times, which can take longer than a case may run on CI",
             [:basic_stats_shuffle]},
            {"is a benchmark", [:measure_shuffle]}
          ])
    )
  end
end
