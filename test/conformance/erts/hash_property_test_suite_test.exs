defmodule Hologram.Conformance.ERTS.HashPropertyTestSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "hash_property_test_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "hash_property_test_SUITE"}, tmp_dir,
      called: [:proper],
      case_timeout: 50_000,
      not_run: [
        {"starts another node, which the client can't do",
         [:test_phash2_no_diff_between_versions]}
      ],
      own_process: true
    )
  end
end
