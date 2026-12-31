defmodule Hologram.Conformance.ERTS.MessageQueueDataSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "message_queue_data_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "message_queue_data_SUITE"}, tmp_dir,
      failing: [
        {"asks for details of a process that the client doesn't have yet (#2312)",
         [:total_heap_size]},
        {"asks for details of a process that the client doesn't have yet (#2312), and past that " <>
           "starts another node, which the client can't do", [:basic]}
      ],
      not_run: [
        {"waits for a process that uses sequential tracing, which the client doesn't have",
         [:change_to_off_heap]}
      ],
      own_process: true
    )
  end
end
