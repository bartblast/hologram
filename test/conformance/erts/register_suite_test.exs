defmodule Hologram.Conformance.ERTS.RegisterSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "register_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "register_SUITE"}, tmp_dir, [])
  end
end
