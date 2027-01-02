defmodule Hologram.Conformance.OTP.MapsSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "maps_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "maps_SUITE"}, tmp_dir,
      # error_info calls the functions of maps by a module name known only at run time.
      called: [:maps],
      failing: [
        {"trace a process, which the client can't do yet (#2329)",
         [
           :t_from_keys_check_trapping,
           :t_from_list_check_trapping,
           :t_keys_trapping,
           :t_values_trapping
         ]}
      ],
      not_run: [
        {"spawns a process that runs without end, which blocks the page until the client " <>
           "can preempt it (#2311)",
         [
           :t_from_keys_kill_process,
           :t_from_list_kill_process,
           :t_keys_kill_process,
           :t_values_kill_process
         ]},
        {"passes without checking anything, since the docs to test are in the module's BEAM file, which " <>
           "the browser doesn't have, and the suite ignores the error for that", [:doctests]}
      ]
    )
  end
end
