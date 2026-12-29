defmodule Hologram.Conformance.ERTS.RefSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "ref_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "ref_SUITE"}, tmp_dir,
      failing: [
        {"starts another node, which the client can't do", [:external_size]}
      ],
      not_run: [
        {"spawns a process that runs without end, which blocks the page until the client " <>
           "can preempt it (#2311)", [:wrap_1]}
      ]
    )
  end
end
