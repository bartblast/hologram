defmodule Hologram.Conformance.OTP.SetsSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "sets_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "sets_SUITE"}, tmp_dir,
      called: [:gb_sets, :ordsets, :sets],
      # union checks sets of up to 1,025 items over and over, which leaves the default limit little
      # margin on CI.
      case_timeout: 30_000,
      failing: [
        {"uses version 1 sets, which the client's port of sets:filter/2 doesn't take (#2602)",
         [:intersection, :is_subset, :subtract]},
        {"overflows the browser's stack until compiled code can pause (#2304)",
         [:filter, :filtermap, :fold, :map]},
        {"asks the code server, which the client doesn't have (#2318), for the module's docs, " <>
           "and past that needs its BEAM file, which the browser doesn't have",
         [:doctests_gb_sets, :doctests_ordsets, :doctests_sets]}
      ]
    )
  end
end
