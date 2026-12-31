defmodule Hologram.Conformance.ERTS.HibernateSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "hibernate_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "hibernate_SUITE"}, tmp_dir,
      failing: [
        {"asks for details of a process that the client doesn't have yet (#2312)",
         [:basic, :dynamic_call, :in_place]},
        {"traces processes, which the client can't do yet (#2329)", [:min_heap_size]}
      ],
      not_run: [
        {"waits until process_info/2 says that a process hibernates, which the client " <>
           "can't tell yet (#2312)", [:no_heap]}
      ],
      own_process: true
    )
  end
end
