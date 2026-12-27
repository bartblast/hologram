defmodule Hologram.Conformance.OTP.JsonSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "json_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "json_SUITE"}, tmp_dir,
      failing: [
        {"asks for the functions the module exports with module_info/1, which the client doesn't " <>
           "have yet (#2973)", [:error_info]},
        {"reads a file of the suite, which the client can't do yet (#1532)",
         [:test_json_test_suite]}
      ]
    )
  end
end
