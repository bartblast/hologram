defmodule Hologram.Conformance.ERTS.BeamSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "beam_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "beam_SUITE"}, tmp_dir,
      failing: [
        {"asks for the BEAM's heap sizes, which the client doesn't have", [:heap_sizes]},
        {"compiles code at runtime, and the client doesn't have the compiler",
         [:beam_init_yregs, :beam_register_cache, :packed_registers, :select_tuple_arity]},
        {"overflows the browser's stack until compiled code can pause (#2304), and past that " <>
           "compiles code at runtime, and the client doesn't have the compiler", [:select_val]},
        {"spawns a process, which the client can't do yet (#2304)", [:apply_last]}
      ]
    )
  end
end
