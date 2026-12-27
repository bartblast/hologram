defmodule Hologram.Conformance.OTP.MapsSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "maps_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "maps_SUITE"}, tmp_dir,
      # error_info calls the functions of maps by a module name known only at run time.
      called: [:maps],
      failing:
        [
          {"expects the errors of maps:get/2 and maps:is_key/2, called by a module name known only " <>
             "at run time, to name them, and the client's always name erlang:map_get/2 and " <>
             "erlang:is_map_key/2, as in calls the compiler sees", [:error_info]},
          {"overflows the browser's stack until compiled code can pause (#2304)",
           [:t_intersect, :t_iterator_1, :t_iterator_2, :t_merge_with]},
          {"spawns a process, which the client can't do yet (#2304)",
           [
             :t_from_keys_check_trapping,
             :t_from_keys_kill_process,
             :t_from_list_check_trapping,
             :t_from_list_kill_process,
             :t_keys_kill_process,
             :t_keys_trapping,
             :t_values_kill_process,
             :t_values_trapping
           ]},
          {"asks the code server, which the client doesn't have (#2318), for the module's docs, " <>
             "and past that needs its BEAM file, which the browser doesn't have", [:doctests]}
        ] ++
          from_otp(29, [
            {"overflows the browser's stack until compiled code can pause (#2304)",
             [:t_order_consistency]}
          ])
    )
  end
end
