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
        {"calls a function its helper module handles with '$handle_undefined_function'/2, which the " <>
           "client doesn't support (#3245)", [:call_format_status]},
        {"need the logger's process, handlers and table, which the client doesn't have (#3219), " <>
           "and past that '$handle_undefined_function'/2 (#3245)",
         [:error_format_status, :format_all_status]},
        {"traces processes, which the client can't do yet (#2329), and past that needs the " <>
           "logger's process, handlers and table (#3219) and '$handle_undefined_function'/2 (#3245)",
         [:terminate_crash_format]},
        {"upgrade code while it runs, which a browser never does",
         [:code_change, :undef_code_change]}
      ],
      own_process: true
    )
  end
end
