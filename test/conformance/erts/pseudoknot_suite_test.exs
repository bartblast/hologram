defmodule Hologram.Conformance.ERTS.PseudoknotSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "pseudoknot_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "pseudoknot_SUITE"}, tmp_dir, [])
  end
end
