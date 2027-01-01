defmodule Hologram.Conformance.ERTS.BsConstructSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "bs_construct_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "bs_construct_SUITE"}, tmp_dir,
      failing: [
        {"expects an error's text to print a term the Erlang way, and the client prints it the " <>
           "Elixir way (#2570)", [:error_info]},
        {"reads its own reductions, which the client doesn't count yet (#2311)", [:reductions]},
        {"starts os_mon, which needs the application controller, and the client doesn't have it",
         [:bs_append_overflow]}
      ],
      not_run: [
        {"starts a process that reads its binaries with process_info/2, which the client can't do " <>
           "yet (#2312), so the process ends with an error the case doesn't expect, and the case " <>
           "waits without end", [:bs_append_offheap]}
      ]
    )
  end
end
