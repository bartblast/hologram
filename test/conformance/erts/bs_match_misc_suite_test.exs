defmodule Hologram.Conformance.ERTS.BsMatchMiscSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "bs_match_misc_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "bs_match_misc_SUITE"}, tmp_dir,
      failing: [
        {"compiles code at runtime, and the client doesn't have the compiler", [:bad_bs_match]},
        {"spawns a process, which the client can't do yet (#2304)", [:otp_7198]}
      ]
    )
  end
end
