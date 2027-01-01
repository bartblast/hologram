defmodule Hologram.Conformance.ERTS.SystemInfoSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "system_info_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "system_info_SUITE"}, tmp_dir,
      failing: [
        {"starts another node, which the client can't do", [:atom_limit, :ets_limit]},
        {"calls the logger process, which the client doesn't have", [:system_logger]},
        {"lists the processes, which the client can't do yet (#2312)", [:process_count]}
      ],
      own_process: true
    )
  end
end
