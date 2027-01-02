defmodule Hologram.Conformance.OTP.DictSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "dict_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "dict_SUITE"}, tmp_dir,
      called: [:dict, :gb_trees, :orddict],
      case_timeout: 30_000,
      not_run:
        from_otp(29, [
          {"pass without checking anything, since the docs to test are in the modules' BEAM files, which " <>
             "the browser doesn't have, and the suite ignores the error for that",
           [:doctests_dict, :doctests_gb_trees, :doctests_orddict]}
        ])
    )
  end
end
