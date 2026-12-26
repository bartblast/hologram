defmodule Hologram.Conformance.ERTS.BsConstructSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "bs_construct_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "bs_construct_SUITE"}, tmp_dir,
      failing: [
        {"evaluates expressions with erl_eval, which calls process_info/2, and the client can't do " <>
           "that until compiled code can pause (#2304)", [:testf]},
        {"expects an error's text to print a term the Erlang way, and the client prints it the " <>
           "Elixir way (#2570)", [:error_info]},
        {"reads its own reductions (#2311), and receives, which the client can't do yet (#2304)",
         [:reductions]},
        {"spawns a process, which the client can't do yet (#2304)",
         [:bs_append_offheap, :copy_writable_binary, :otp_7422]},
        {"starts os_mon, which needs the application controller, and the client doesn't have it",
         [:bs_append_overflow]}
      ]
    )
  end
end
