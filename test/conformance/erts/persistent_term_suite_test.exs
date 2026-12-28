defmodule Hologram.Conformance.ERTS.PersistentTermSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "persistent_term_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "persistent_term_SUITE"}, tmp_dir,
      # error_info calls the functions of persistent_term by names known only at run time.
      called: [:persistent_term],
      failing: [
        {"asks for the BEAM's own hash of a term with erts_debug:get_internal_state/1, which the " <>
           "client doesn't have, and past that waits for a message, which a case can't do until " <>
           "it runs in its own process (#2996)", [:get_put_colliding_bucket]},
        {"checks the BEAM's exact memory sizes, reads the state of its table of persistent terms " <>
           "with erts_debug:get_internal_state/1 and calls erts_debug:size_shared/1, which the " <>
           "client doesn't have, and past that waits for a message, which a case can't do until " <>
           "it runs in its own process (#2996)", [:info]},
        {"loads a NIF, which the client can't do", [:destruction]},
        {"reads the state of the BEAM's table of persistent terms and the BEAM's own hash of a " <>
           "term with erts_debug:get_internal_state/1 and calls erts_debug:size_shared/1, which " <>
           "the client doesn't have, and past that waits for a message, which a case can't do " <>
           "until it runs in its own process (#2996)", [:collisions]},
        {"reads the state of the BEAM's table of persistent terms with " <>
           "erts_debug:get_internal_state/1 and calls erts_debug:size_shared/1, which the client " <>
           "doesn't have, and past that waits for a message, which a case can't do until it runs " <>
           "in its own process (#2996)",
         [
           :basic,
           :get_trapping,
           :info_trapping,
           :keys,
           :killed_while_trapping,
           :off_heap_values,
           :purging,
           :sharing
         ]},
        {"waits for a message, which a case can't do until it runs in its own process (#2996)",
         [
           :killed_while_trapping_erase,
           :killed_while_trapping_put,
           :non_message_signal,
           :whole_message
         ]},
        {"writes a file, which the client can't do yet (#1532), and past that starts another " <>
           "node, which it can't do", [:init_restart]}
      ],
      not_run: [
        {"spawns processes that run without end, which block the page until the client can " <>
           "preempt them (#2311)", [:get_all_race]}
      ]
    )
  end
end
