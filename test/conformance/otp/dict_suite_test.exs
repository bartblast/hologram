defmodule Hologram.Conformance.OTP.DictSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "dict_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "dict_SUITE"}, tmp_dir,
      called: [:dict, :gb_trees, :orddict],
      case_timeout: 30_000,
      failing:
        from_otp(29, [
          {"read the module's docs from its BEAM file, which the client can't do yet (#1532), " <>
             "and past that need the file, which the browser doesn't have",
           [:doctests_dict, :doctests_gb_trees, :doctests_orddict]}
        ]),
      own_process: true
    )
  end
end
