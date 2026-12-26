defmodule Hologram.Conformance.ERTS.BsMatchBinSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "bs_match_bin_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "bs_match_bin_SUITE"}, tmp_dir,
      failing: [
        {"overflows the browser's stack until compiled code can pause (#2304)", [:empty_binary]}
      ]
    )
  end
end
