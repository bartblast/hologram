defmodule Hologram.Conformance.ERTS.DecodePacketSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "decode_packet_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "decode_packet_SUITE"}, tmp_dir, [])
  end
end
