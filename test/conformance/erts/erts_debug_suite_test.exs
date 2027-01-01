defmodule Hologram.Conformance.ERTS.ErtsDebugSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "erts_debug_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "erts_debug_SUITE"}, tmp_dir,
      # flat_size_big counts the words of a term with 134 million shared list cells, which can take
      # longer than the default limit.
      case_timeout: 50_000,
      failing: [
        {"lists the BEAM's instructions, which the client doesn't have", [:instructions]},
        {"measures the BEAM's C stack, which the client doesn't have", [:stack_check]},
        {"needs a port, and the client has none, and past that calls :erts_debug.copy_shared/2, " <>
           "which the client doesn't have", [:t_copy_shared]},
        {"changes the current directory, which a case can't do until it runs in its own process " <>
           "(#2996), and past that disassembles the BEAM's code, which the client doesn't have",
         [:df]},
        {"starts another node, which the client can't do", [:alloc_blocks_size]}
      ]
    )
  end
end
