defmodule Hologram.Conformance.OTP.SupervisorSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  # All the cases together take several minutes, and longer on CI.
  @tag timeout: 1_200_000
  test "supervisor_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "supervisor_SUITE"}, tmp_dir,
      called: [
        :naughty_child,
        :supervisor_1,
        :supervisor_2,
        :supervisor_3,
        :supervisor_4,
        :supervisor_SUITE,
        :supervisor_deadlock
      ],
      # The limit the suite sets for its own cases. scale_start_stop_many_children starts and stops
      # 101,000 children, which takes about 15 seconds on CI.
      case_timeout: 60_000,
      failing: [
        {"ask process_info/2 for the current function of a process, which the client doesn't know " <>
           "(#2312)", [:auto_hibernate, :child_adm, :child_adm_simple]},
        {"needs the logger's process, handlers and table, which the client doesn't have (#3219)",
         [:external_start_no_progress_log]},
        {"needs the logger's process, handlers and table, which the client doesn't have (#3219), " <>
           "and past that the real heap size of a process (#2312)",
         [:simple_one_for_one_corruption]},
        {"traces processes, which the client can't do yet (#2329)", [:order_of_children]},
        {"starts an application from files on the disk, which the browser doesn't have",
         [:faulty_application_shutdown]},
        {"upgrade code while it runs, which a browser never does",
         [
           :code_change,
           :code_change_map,
           :code_change_simple,
           :code_change_simple_map,
           :significant_upgrade_all_any,
           :significant_upgrade_all_never,
           :significant_upgrade_any_all,
           :significant_upgrade_any_never,
           :significant_upgrade_child,
           :significant_upgrade_never_all,
           :significant_upgrade_never_any
         ]}
      ],
      own_process: true
    )
  end
end
