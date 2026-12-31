defmodule Hologram.Conformance.ERTS.CodeParallelLoadSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "code_parallel_load_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "code_parallel_load_SUITE"}, tmp_dir,
      failing: [
        {"wait for a message, which a case can't do until it runs in its own process (#2996), " <>
           "and past that compile code and load it, which the client can't do yet (#2330)",
         [:many_load_distributed_only_once, :multiple_load_check_purge_repeat]}
      ]
    )
  end
end
