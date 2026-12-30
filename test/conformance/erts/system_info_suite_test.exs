defmodule Hologram.Conformance.ERTS.SystemInfoSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "system_info_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "system_info_SUITE"}, tmp_dir,
      failing: [
        {"starts another node, which the client can't do", [:atom_limit, :ets_limit]},
        {"calls the logger process, which the client doesn't have", [:system_logger]},
        {"asks for system info that the client doesn't have yet (#3199)",
         [
           :atom_count,
           :ets_count,
           :heap_size,
           :memory,
           :misc_smoke_tests,
           :process_count,
           :procs_bug,
           :system_version
         ]}
      ],
      own_process: true
    )
  end
end
