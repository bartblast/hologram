defmodule Hologram.Conformance.ERTS.PrimEvalSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "prim_eval_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "prim_eval_SUITE"}, tmp_dir,
      failing: [
        {"uses up reductions with bump_reductions/1, which the client doesn't have yet (#2311)",
         [:"ERL-365"]}
      ],
      own_process: true
    )
  end
end
