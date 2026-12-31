defmodule Hologram.Conformance.OTP.GenFsmSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "gen_fsm_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "gen_fsm_SUITE"}, tmp_dir,
      called: [:dummy_via, :gen_fsm_SUITE, :oc_fsm],
      case_timeout: 15_000,
      failing: [
        {"ask process_info/2 for the current function of a process, which the client doesn't know " <>
           "(#2312)", [:auto_hibernate, :hibernate]},
        {"register a global name, and the client doesn't have the global name server (#3220)",
         [:call_format_status, :enter_loop, :start10, :start11, :start7]},
        {"need the logger's process, handlers and table, which the client doesn't have (#3219)",
         [:error_format_status, :shutdown, :terminate_crash_format, :undef_handle_info]},
        {"upgrades code while it runs, which a browser never does", [:undef_code_change]}
      ],
      own_process: true
    )
  end
end
