defmodule Hologram.Conformance.OTP.GenEventSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "gen_event_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "gen_event_SUITE"}, tmp_dir,
      called: [:dummy1_h, :dummy_h, :dummy_via, :gen_event_SUITE, :oc_event],
      case_timeout: 15_000,
      failing: [
        {"ask process_info/2 for the current function of a process, which the client doesn't know " <>
           "(#2312)", [:auto_hibernate, :hibernate]},
        {"registers a global name, and the client doesn't have the global name server (#3220)",
         [:start]},
        {"registers a global name, and the client doesn't have the global name server (#3220), and " <>
           "past that expects the real heap size of a process (#2312)", [:start_opt]},
        {"need the logger's process, handlers and table, which the client doesn't have (#3219)",
         [:error_format_status, :undef_handle_info]},
        {"upgrades code while it runs, which a browser never does", [:undef_code_change]}
      ],
      own_process: true
    )
  end
end
