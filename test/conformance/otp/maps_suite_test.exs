defmodule Hologram.Conformance.OTP.MapsSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "maps_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "maps_SUITE"}, tmp_dir,
      failing: [
        {"asks for the functions the module exports with module_info/1, which the client doesn't " <>
           "have yet (#2973)", [:error_info]},
        {"wait for a message, which a case can't do until it runs in its own process (#2996)",
         [
           :t_from_keys_check_trapping,
           :t_from_list_check_trapping,
           :t_keys_trapping,
           :t_values_trapping
         ]},
        {"asks the code server, which the client doesn't have (#2318), for the module's docs, " <>
           "and past that needs its BEAM file, which the browser doesn't have", [:doctests]}
      ],
      not_run: [
        {"spawns a process that runs without end, which blocks the page until the client " <>
           "can preempt it (#2311)",
         [
           :t_from_keys_kill_process,
           :t_from_list_kill_process,
           :t_keys_kill_process,
           :t_values_kill_process
         ]}
      ]
    )
  end
end
