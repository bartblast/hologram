defmodule Hologram.Conformance.OTP.ErlEvalSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "erl_eval_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "erl_eval_SUITE"}, tmp_dir,
      # The code the cases evaluate calls functions of the suite, like simple/0.
      called: [:erl_eval_SUITE],
      failing: [
        {"evaluates the send operator by calling :erlang.!/2, which the client doesn't " <>
           "have", [:simple_cases]}
      ]
    )
  end
end
