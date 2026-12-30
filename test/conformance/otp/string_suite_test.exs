defmodule Hologram.Conformance.OTP.StringSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "string_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "string_SUITE"}, tmp_dir,
      called: [:string],
      failing:
        [
          {"waits for a message, which a case can't do until it runs in its own process " <>
             "(#2996), and past that reads a file of the suite, which the page doesn't have",
           [:meas]}
        ] ++
          from_otp(29, [
            {"asks the code server, which the client doesn't have (#2318), for the module's docs, " <>
               "and past that needs its BEAM file, which the browser doesn't have", [:doctests]}
          ])
    )
  end
end
