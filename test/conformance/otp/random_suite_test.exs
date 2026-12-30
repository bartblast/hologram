defmodule Hologram.Conformance.OTP.RandomSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "random_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "random_SUITE"}, tmp_dir,
      failing: [
        {"wait for a message, which a case can't do until it runs in its own process (#2996)",
         [:seed, :seed0]}
      ]
    )
  end
end
