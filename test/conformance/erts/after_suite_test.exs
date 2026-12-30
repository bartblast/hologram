defmodule Hologram.Conformance.ERTS.AfterSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "after_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "after_SUITE"}, tmp_dir,
      # t_after waits for a minute.
      case_timeout: 100_000,
      own_process: true
    )
  end
end
