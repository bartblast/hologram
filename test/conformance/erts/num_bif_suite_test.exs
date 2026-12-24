defmodule Hologram.Conformance.ERTS.NumBifSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "num_bif_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "num_bif_SUITE"}, tmp_dir,
      # t_integer_to_string_large converts very large integers, which can take longer than the
      # default limit.
      case_timeout: 50_000,
      not_run: [
        {"makes tens of thousands of failing calls, and caught errors are slow on the client (#2843), " <>
           "so it takes longer than a case may run", [:t_string_to_integer]}
      ]
    )
  end
end
