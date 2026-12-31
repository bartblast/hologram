defmodule Hologram.Conformance.OTP.SetsSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "sets_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "sets_SUITE"}, tmp_dir,
      called: [:gb_sets, :ordsets, :sets],
      # union checks sets of up to 1,025 items over and over, which leaves the default limit little
      # margin on CI.
      case_timeout: 30_000,
      failing: [
        {"open the modules' BEAM files to read their docs, which the client can't do yet (#3184), " <>
           "and past that need the files, which the browser doesn't have",
         [:doctests_gb_sets, :doctests_ordsets, :doctests_sets]}
      ]
    )
  end
end
