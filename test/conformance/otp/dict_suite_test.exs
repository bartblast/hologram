defmodule Hologram.Conformance.OTP.DictSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "dict_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "dict_SUITE"}, tmp_dir,
      called: [:dict, :gb_trees, :orddict],
      case_timeout: 30_000
    )
  end
end
