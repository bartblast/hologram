defmodule Hologram.Conformance.ERTS.MapSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "map_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "map_SUITE"}, tmp_dir,
      # t_build_and_match_literals_large calls maps:size/1 by a name known only at run time.
      called: [:maps],
      # t_bif_build_and_check compares maps of up to 750 keys over and over, and t_map_compare makes
      # over a hundred thousand comparisons before it spawns a process. Both can take longer than the
      # default limit.
      case_timeout: 50_000,
      failing:
        [
          {"builds its map from keys that collide in the BEAM's own hash of a term",
           [:t_bif_map_next]},
          {"calls erts_internal:term_to_string/2, which only the BEAM has", [:t_map_display]},
          {"checks how the BEAM stores maps in memory",
           [:t_hashmap_balance, :t_update_assoc_sharing]},
          {"reads the BEAM's own tuple of a map's keys, which the client doesn't have",
           [:t_bif_map_merge]},
          {"starts another node, which the browser can't do", [:t_gc_rare_map_overflow]},
          {"wait for a message, which a case can't do until it runs in its own process (#2996)",
           [:t_guard_receive, :t_guard_receive_large, :t_map_compare]},
          {"traces calls, which the client can't do yet (#2329)", [:t_tracing]}
        ] ++
          from_otp("28.5.0.9", [
            {"starts another node, which the browser can't do", [:t_erts_internal_order]}
          ]),
      not_run: [
        {"measures the speed of map lookups with millions of them, and checks no results",
         [:benchmarks]}
      ]
    )
  end
end
