defmodule Hologram.Conformance.OTP.UriStringSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "uri_string_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "uri_string_SUITE"}, tmp_dir,
      failing:
        from_otp(29, [
          {"reads a file of the suite and the module's docs from its BEAM file, which the client " <>
             "can't do yet (#1532), and past that needs the BEAM file, which the browser doesn't have",
           [:doctests]}
        ])
    )
  end
end
