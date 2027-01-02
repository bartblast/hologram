defmodule Hologram.Conformance.OTP.GenStatemSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  # All the cases together can take over the default 10 minutes on a slow CI machine.
  @tag timeout: 1_200_000
  test "gen_statem_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "gen_statem_SUITE"}, tmp_dir,
      called: [:dummy_via, :format_status_statem, :gen_statem_SUITE, :oc_statem],
      case_timeout: 15_000,
      failing: [
        {"ask process_info/2 for the current function of a process, which the client doesn't know " <>
           "(#2312)", [:auto_hibernate, :hibernate]},
        {"start another node, which the client can't do", [:stop10, :stop8, :stop9]},
        {"need OTP's old error logger, which the client doesn't have (#3308)",
         [:error_format_status, :format_all_status]},
        {"traces processes, which the client can't do yet (#2329), and past that needs " <>
           "OTP's old error logger (#3308)", [:terminate_crash_format]},
        {"upgrade code while it runs, which a browser never does",
         [:code_change, :undef_code_change]}
      ]
    )
  end
end
