defmodule Hologram.Conformance.ERTS.CodeParallelLoadSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "code_parallel_load_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "code_parallel_load_SUITE"}, tmp_dir,
      failing: [
        {"compile code (#3298) and load it (#3297), which the client can't do yet",
         [:many_load_distributed_only_once, :multiple_load_check_purge_repeat]}
      ]
    )
  end
end
