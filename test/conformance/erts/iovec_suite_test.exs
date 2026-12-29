defmodule Hologram.Conformance.ERTS.IovecSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "iovec_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "iovec_SUITE"}, tmp_dir, [])
  end
end
