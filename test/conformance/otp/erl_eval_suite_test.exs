defmodule Hologram.Conformance.OTP.ErlEvalSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "erl_eval_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "erl_eval_SUITE"}, tmp_dir,
      # The code the cases evaluate calls functions of the suite, like simple/0.
      called: [:erl_eval_SUITE],
      failing: [
        {"evaluates the send operator by calling :erlang.!/2, which the client doesn't have, and " <>
           "past that evaluates a receive, which uses up reductions with bump_reductions/1, which " <>
           "the client doesn't have yet (#2311), and waits for a message, which a case can't do " <>
           "until it runs in its own process (#2996)", [:simple_cases]}
      ]
    )
  end
end
