defmodule Hologram.Conformance.OTP.QueueSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "queue_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "queue_SUITE"}, tmp_dir,
      called: [:queue],
      failing:
        from_otp(29, [
          {"reads the module's docs from its BEAM file, which the client can't do yet (#1532), " <>
             "and past that needs the file, which the browser doesn't have", [:doctests]}
        ])
    )
  end
end
