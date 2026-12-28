defmodule Hologram.Conformance.ERTS.MatchSpecSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "match_spec_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "match_spec_SUITE"}, tmp_dir,
      failing: [
        {"starts another node, which the client can't do", [:boxed_and_small]},
        {"starts another node, which the client can't do, and past that uses match specs for " <>
           "tracing, which it can't do yet either (#2329)", [:faulty_seq_trace]},
        {"uses match specs for tracing, which the client can't do yet (#2329)",
         [:bignums, :destructive_in_test_bif, :empty_list, :guard_bifs]}
      ],
      not_run: [
        {"traces processes, which the client can't do yet (#2329)",
         [
           :caller_and_return_to,
           :ms_trace2,
           :ms_trace3,
           :ms_trace_dead,
           :otp_9422,
           :silent,
           :silent_no_ms,
           :silent_test,
           :test_1,
           :test_2,
           :test_3,
           :test_4a,
           :test_4b,
           :test_5a,
           :test_5b,
           :test_6,
           :trace_control_word
         ]}
      ]
    )
  end
end
