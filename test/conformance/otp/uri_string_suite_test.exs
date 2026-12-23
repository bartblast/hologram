defmodule Hologram.Conformance.OTP.UriStringSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "uri_string_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "uri_string_SUITE"}, tmp_dir,
      failing:
        [
          {"overflows the browser's stack until compiled code can pause (#2304)",
           [:recompose_autogen, :parse_recompose_autogen]}
        ] ++
          from_otp(29, [
            {"reads a file of the suite, which the client can't do yet (#1532), and past that asks the " <>
               "code server, which the client doesn't have (#2318), for the module's docs",
             [:doctests]}
          ])
    )
  end
end
