defmodule Hologram.Conformance.OTP.RandomSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "random_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "random_SUITE"}, tmp_dir,
      failing: [
        {"spawns a process, which the client can't do yet (#2304)", [:seed, :seed0]}
      ]
    )
  end
end
