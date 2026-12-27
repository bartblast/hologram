defmodule Hologram.Conformance.OTP.ErlEvalSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "erl_eval_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "erl_eval_SUITE"}, tmp_dir,
      # The code the cases evaluate calls functions of the suite, like simple/0.
      called: [:erl_eval_SUITE],
      failing: [
        {"overflows the browser's stack until compiled code can pause (#2304)", [:funs]},
        {"receives a message, which the client can't do yet (#2304)", [:simple_cases]}
      ]
    )
  end
end
