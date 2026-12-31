defmodule Hologram.Conformance.ERTS.PrimEvalSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "prim_eval_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "prim_eval_SUITE"}, tmp_dir, own_process: true)
  end
end
