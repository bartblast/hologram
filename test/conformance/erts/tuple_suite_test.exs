defmodule Hologram.Conformance.ERTS.TupleSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "tuple_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "tuple_SUITE"}, tmp_dir,
      # t_list_to_tuple makes a list of 16,777,216 items, which can take longer than the default limit.
      case_timeout: 50_000,
      failing: [
        {"compiles code at runtime, and the client doesn't have the compiler",
         [:get_two_tuple_elements]},
        {"calls garbage_collect/2, which receives a message, and the client can't do that yet (#2304)",
         [:record_update]}
      ],
      not_run: [
        {"skips itself without memsup, which the client doesn't have",
         [
           :t_append_element_upper_boundry,
           :t_list_to_upper_boundry_tuple,
           :t_make_upper_boundry_tuple_2
         ]}
      ]
    )
  end
end
