defmodule Hologram.Conformance.ERTS.BsMatchTailSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "bs_match_tail_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "bs_match_tail_SUITE"}, tmp_dir, [])
  end
end
