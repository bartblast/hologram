defmodule Hologram.Conformance.OTP.GenServerSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  # All the cases together can take over the default 10 minutes on a slow CI machine.
  @tag timeout: 1_200_000
  test "gen_server_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "gen_server_SUITE"}, tmp_dir,
      called: [:dummy_via, :format_status_server, :gen_server_SUITE, :oc_server],
      case_timeout: 15_000,
      failing: [
        {"ask process_info/2 for the current function of a process, which the client doesn't know " <>
           "(#2312)",
         [
           :auto_hibernate,
           :handle_event_timeout,
           :handle_event_timeout_infinity,
           :hibernate,
           :start_event_timeout
         ]},
        {"start another node, which the client can't do",
         [
           :call_remote1,
           :call_remote2,
           :call_remote3,
           :call_remote_n1,
           :call_remote_n2,
           :call_remote_n3,
           :cast_fast,
           :multicall_recv_opt_noconnection,
           :multicall_recv_opt_success,
           :multicall_recv_opt_timeout,
           :multicall_remote,
           :multicall_remote_old1,
           :multicall_remote_old2,
           :send_request,
           :stop10,
           :stop8,
           :stop9
         ]},
        {"use the global name server, which the client doesn't have (#3220)",
         [
           :call_format_status,
           :multicall_down,
           :otp_5854,
           :otp_7669,
           :spec_init,
           :spec_init_global_registered_parent,
           :start,
           :stop6
         ]},
        {"need the logger's process, handlers and table, which the client doesn't have (#3219)",
         [
           :crash,
           :crash_in_format_status,
           :error_format_status,
           :format_all_status,
           :terminate_crash_format,
           :throw_in_format_status,
           :undef_handle_info
         ]},
        {"monitors the server after its start and expects the reason of its crash, but on the " <>
           "client the server has already crashed by then", [:undef_handle_continue]},
        {"upgrades code while it runs, which a browser never does", [:undef_code_change]}
      ],
      not_run: [
        {"runs for longer than the time limit (#3196)", [:call_with_huge_message_queue]}
      ],
      own_process: true
    )
  end
end
