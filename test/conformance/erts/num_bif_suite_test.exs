defmodule Hologram.Conformance.ERTS.NumBifSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "num_bif_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "num_bif_SUITE"}, tmp_dir,
      # t_string_to_integer converts over a thousand numbers in each of 35 bases and makes tens of
      # thousands of failing calls, which takes over half a minute, and longer on CI.
      case_timeout: 120_000
    )
  end
end
