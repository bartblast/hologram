defmodule Hologram.Conformance.ERTS.NumBifSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "num_bif_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "num_bif_SUITE"}, tmp_dir,
      # t_integer_to_string_large converts very large integers, which can take longer than the
      # default limit.
      case_timeout: 50_000,
      not_run: [
        {"converts over a thousand numbers in each of 35 bases and makes tens of thousands of failing " <>
           "calls, which takes more than half the time a case may run", [:t_string_to_integer]}
      ]
    )
  end
end
