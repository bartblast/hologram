defmodule Hologram.Conformance.ERTS.BeamLiteralsSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "beam_literals_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "beam_literals_SUITE"}, tmp_dir,
      failing: [
        {"compiles code at runtime, and the client doesn't have the compiler",
         [:literal_case_expression, :literal_type_tests]},
        {"spawns a process, which the client can't do yet (#2304)", [:receiving]}
      ]
    )
  end
end
