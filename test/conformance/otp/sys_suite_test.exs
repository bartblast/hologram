defmodule Hologram.Conformance.OTP.SysSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "sys_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "sys_SUITE"}, tmp_dir,
      called: [:sys_SUITE, :sys_sp1, :sys_sp2],
      case_timeout: 15_000,
      failing: [
        {"needs the suite's private folder, and the client has no files yet (#1532)",
         [:log_to_file]}
      ],
      not_run: [
        {"waits for the answer of Common Test's group leader, which the client doesn't have",
         [:trace]}
      ],
      own_process: true
    )
  end
end
