defmodule Hologram.Conformance.ERTS.FunSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "fun_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "fun_SUITE"}, tmp_dir,
      failing: [
        {"needs a port, and the client has none", [:fun_to_port, :ordering]},
        {"starts another node, which the client can't do", [:t_arity]},
        {"writes a file, which the client can't do yet (#3180), and past that compiles it, " <>
           "and the client doesn't have the compiler", [:spurious_badfun]}
      ]
    )
  end
end
