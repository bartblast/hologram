defmodule Hologram.Conformance.OTP.QueueSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "queue_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "queue_SUITE"}, tmp_dir,
      called: [:queue],
      failing:
        [{"overflows the browser's stack until compiled code can pause (#2304)", [:oops]}] ++
          from_otp(29, [
            {"asks the code server, which the client doesn't have (#2318), for the module's docs, " <>
               "and past that needs its BEAM file, which the browser doesn't have", [:doctests]}
          ])
    )
  end
end
