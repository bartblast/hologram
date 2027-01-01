defmodule Hologram.Conformance.OTP.JsonSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "json_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "json_SUITE"}, tmp_dir,
      # error_info calls the functions of json by a module name known only at run time.
      called: [:json, :proper],
      case_timeout: 50_000,
      not_run: [
        {"finds none of the files it checks, which the page doesn't have, so it passes without " <>
           "checking anything", [:test_json_test_suite]}
      ],
      own_process: true
    )
  end
end
