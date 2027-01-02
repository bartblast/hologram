defmodule Hologram.Conformance.OTP.GenEventSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "gen_event_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "gen_event_SUITE"}, tmp_dir,
      called: [:dummy1_h, :dummy_h, :dummy_via, :gen_event_SUITE, :oc_event],
      case_timeout: 15_000,
      failing: [
        {"expects the real heap size of a process (#3346)", [:start_opt]},
        {"need the logger's process, handlers and table, which the client doesn't have (#3219)",
         [:error_format_status, :undef_handle_info]},
        {"upgrades code while it runs, which a browser never does", [:undef_code_change]}
      ]
    )
  end
end
