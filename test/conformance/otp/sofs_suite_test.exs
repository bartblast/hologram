defmodule Hologram.Conformance.OTP.SofsSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "sofs_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "sofs_SUITE"}, tmp_dir,
      not_run: [
        {"passes without checking anything, since the docs to test are in the module's BEAM file, which " <>
           "the browser doesn't have, and the suite ignores the error for that", [:doctests]}
      ]
    )
  end
end
