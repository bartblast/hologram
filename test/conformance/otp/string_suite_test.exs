defmodule Hologram.Conformance.OTP.StringSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "string_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "string_SUITE"}, tmp_dir,
      called: [:string],
      failing:
        [
          {"waits for a message, which a case can't do until it runs in its own process " <>
             "(#2996), and past that reads a file, which the client can't do yet (#1532)",
           [:meas]}
        ] ++
          from_otp(29, [
            {"reads the module's docs from its BEAM file, which the client can't do yet (#1532), " <>
               "and past that needs the file, which the browser doesn't have", [:doctests]}
          ])
    )
  end
end
