defmodule Hologram.Conformance.ERTS.BeamSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "beam_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "beam_SUITE"}, tmp_dir,
      # packed_registers builds the source of a module with hundreds of variables before it fails,
      # which takes longer than the default limit.
      case_timeout: 50_000,
      failing: [
        {"compiles code at runtime, and the client doesn't have the compiler",
         [
           :beam_init_yregs,
           :beam_register_cache,
           :packed_registers,
           :select_tuple_arity,
           :select_val
         ]}
      ]
    )
  end
end
