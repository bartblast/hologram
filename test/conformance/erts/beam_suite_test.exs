defmodule Hologram.Conformance.ERTS.BeamSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "beam_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "beam_SUITE"}, tmp_dir,
      # packed_registers builds the source of a module with hundreds of variables before it fails,
      # which takes longer than the default limit.
      case_timeout: 50_000,
      failing: [
        {"asks for the BEAM's heap sizes, which the client doesn't have", [:heap_sizes]},
        {"compiles code at runtime, and the client doesn't have the compiler",
         [:beam_init_yregs, :beam_register_cache, :select_tuple_arity]},
        {"wait for a message, which a case can't do until it runs in its own process " <>
           "(#2996), and past that compile code at runtime, and the client doesn't have the " <>
           "compiler", [:packed_registers, :select_val]},
        {"waits for a message, which a case can't do until it runs in its own process (#2996)",
         [:apply_last]}
      ]
    )
  end
end
