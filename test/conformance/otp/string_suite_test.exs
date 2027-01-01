defmodule Hologram.Conformance.OTP.StringSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "string_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "string_SUITE"}, tmp_dir,
      called: [:string],
      failing:
        from_otp(29, [
          {"reads the module's docs from its BEAM file, which the client can't do yet (#1532), " <>
             "and past that needs the file, which the browser doesn't have", [:doctests]}
        ]),
      not_run: [
        {"reads a file in another process, which the client can't do yet (#1532), and waits almost " <>
           "2 minutes for its answer", [:meas]}
      ]
    )
  end
end
