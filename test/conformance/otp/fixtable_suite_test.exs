defmodule Hologram.Conformance.OTP.FixtableSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "fixtable_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "fixtable_SUITE"}, tmp_dir,
      failing: [
        {"start the Dets server under a supervisor of the kernel app, which doesn't run on the " <>
           "client",
         [
           :insert_same_key,
           :multiple_fixes,
           :multiple_processes,
           :other_process_closes,
           :owner_dies
         ]}
      ],
      own_process: true
    )
  end
end
