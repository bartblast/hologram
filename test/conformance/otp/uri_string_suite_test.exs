defmodule Hologram.Conformance.OTP.UriStringSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "uri_string_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "uri_string_SUITE"}, tmp_dir,
      failing:
        from_otp(29, [
          {"reads a file of the suite, which a case can't do until it runs in its own process " <>
             "(#2996), and past that needs the file, which the page doesn't have, and asks the " <>
             "code server, which the client doesn't have (#2318), for the module's docs",
           [:doctests]}
        ])
    )
  end
end
