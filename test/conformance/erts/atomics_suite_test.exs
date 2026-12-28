defmodule Hologram.Conformance.ERTS.AtomicsSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "atomics_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "atomics_SUITE"}, tmp_dir, [])
  end
end
