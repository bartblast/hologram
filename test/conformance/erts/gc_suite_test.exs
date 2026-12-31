defmodule Hologram.Conformance.ERTS.GcSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "gc_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "gc_SUITE"}, tmp_dir,
      failing: [
        {"asks for details of a process that the client doesn't have yet (#2312)",
         [:max_heap_size]},
        {"traces processes, which the client can't do yet (#2329)",
         [:gc_dirty_exec_proc, :minor_major_gc_option_async, :minor_major_gc_option_self]}
      ],
      not_run: [
        {"waits for the BEAM to end a process whose heap is over its limit, which the " <>
           "client can't do yet (#2710)", [:max_heap_size_large_hfrag]}
      ],
      own_process: true
    )
  end
end
