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
           "the client can interrupt them (#2311)", [:erl_1199]},
        {"needs a receive to skip the 500,000 messages older than its reference, which " <>
           "the client doesn't do yet (#3196)",
         [:call_with_huge_message_queue, :multi_recv_opt, :multi_recv_opt_clear]}
      ],
      own_process: true
    )
  end
end
