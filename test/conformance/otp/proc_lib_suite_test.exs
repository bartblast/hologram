defmodule Hologram.Conformance.OTP.ProcLibSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "proc_lib_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "proc_lib_SUITE"}, tmp_dir,
      called: [:proc_lib_SUITE],
      case_timeout: 15_000,
      failing: [
        {"need the logger's process, handlers and table, which the client doesn't have (#3219)",
         [:crash, :hibernate, :report_cb, :t_format, :t_format_arbitrary]},
        {"starts another node, which the client can't do", [:stop]}
      ],
      own_process: true
    )
  end
end
