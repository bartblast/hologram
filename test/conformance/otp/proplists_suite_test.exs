defmodule Hologram.Conformance.OTP.ProplistsSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "proplists_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "proplists_SUITE"}, tmp_dir,
      not_run: [
        {"goes through all 40,320 orderings of a list, which takes longer than a case may run",
         [:map_conversion]}
      ]
    )
  end
end
