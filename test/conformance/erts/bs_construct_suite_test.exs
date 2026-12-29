defmodule Hologram.Conformance.ERTS.BsConstructSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "bs_construct_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "bs_construct_SUITE"}, tmp_dir,
      failing: [
        {"expects an error's text to print a term the Erlang way, and the client prints it the " <>
           "Elixir way (#2570)", [:error_info]},
        {"waits for a message, which a case can't do until it runs in its own process " <>
           "(#2996), and past that reads its own reductions, which the client doesn't count yet " <>
           "(#2311)", [:reductions]},
        {"wait for a message, which a case can't do until it runs in its own process (#2996)",
         [:bs_append_offheap, :copy_writable_binary]},
        {"starts os_mon, which needs the application controller, and the client doesn't have it",
         [:bs_append_overflow]}
      ]
    )
  end
end
