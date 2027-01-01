defmodule Hologram.Conformance.OTP.StringSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "string_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "string_SUITE"}, tmp_dir,
      called: [:string],
      failing:
        from_otp(29, [
          {"opens the module's BEAM file to read its docs, which the client can't do yet (#3184), " <>
             "and past that needs the file, which the browser doesn't have", [:doctests]}
        ]),
      not_run: [
        {"reads a file of the suite, which the page doesn't have, in another process, and waits " <>
           "almost 2 minutes for its answer", [:meas]}
      ]
    )
  end
end
