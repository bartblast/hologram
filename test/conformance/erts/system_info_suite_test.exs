defmodule Hologram.Conformance.ERTS.SystemInfoSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "system_info_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "system_info_SUITE"}, tmp_dir,
      # process_count spawns up to 12,456 processes at a time, which can take longer than the default
      # limit.
      case_timeout: 50_000,
      failing: [
        {"starts another node, which the client can't do", [:atom_limit, :ets_limit]},
        {"calls the logger process, which the client doesn't have", [:system_logger]}
      ]
    )
  end
end
