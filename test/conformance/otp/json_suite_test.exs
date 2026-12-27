defmodule Hologram.Conformance.OTP.JsonSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "json_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "json_SUITE"}, tmp_dir,
      # error_info calls the functions of json by a module name known only at run time.
      called: [:json],
      failing: [
        {"reads a file of the suite, which the client can't do yet (#1532)",
         [:test_json_test_suite]}
      ]
    )
  end
end
