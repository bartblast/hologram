defmodule Hologram.Conformance.ERTS.FloatSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "float_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "float_SUITE"}, tmp_dir,
      # cmp_bignum can take longer than the default limit.
      case_timeout: 50_000,
      failing: [
        {"loads a C driver, which the browser can't do", [:fp_drv]},
        {"starts another node and loads a C driver, which the browser can't do", [:fp_drv_thread]}
      ]
    )
  end
end
