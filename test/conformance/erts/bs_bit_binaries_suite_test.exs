defmodule Hologram.Conformance.ERTS.BsBitBinariesSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "bs_bit_binaries_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "bs_bit_binaries_SUITE"}, tmp_dir,
      failing: [
        {"looks at how the BEAM stores a binary with erts_debug:get_internal_state/1, " <>
           "which the client doesn't have", [:append]},
        {"wait for a message, which a case can't do until it runs in its own process (#2996)",
         [:send_and_receive, :send_and_receive_alot]}
      ]
    )
  end
end
