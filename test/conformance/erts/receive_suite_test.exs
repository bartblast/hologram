defmodule Hologram.Conformance.ERTS.ReceiveSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "receive_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "receive_SUITE"}, tmp_dir,
      failing: [
        {"starts another node, which the client can't do",
         [:multi_recv_opt_cla, :multi_recv_opt_clear_cla]}
      ],
      not_run: [
        {"has two processes give each other work without end, which blocks the page until " <>
           "the client can interrupt them (#2311)", [:erl_1199]}
      ],
      own_process: true
    )
  end
end
