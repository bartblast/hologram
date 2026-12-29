defmodule Hologram.Conformance.ERTS.NestedSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "nested_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "nested_SUITE"}, tmp_dir, [])
  end
end
