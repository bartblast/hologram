defmodule Hologram.Conformance.OTP.ErlPpSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "erl_pp_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "erl_pp_SUITE"}, tmp_dir,
      # hook gives erl_pp the suite's ehook/6 by its module and function name.
      called: [:erl_pp_SUITE],
      failing:
        [
          {"compile a file, and the client doesn't have the compiler",
           [
             :bits,
             :block,
             :call,
             :case1,
             :form_vars,
             :func,
             :head_tail,
             :if_then,
             :import_export,
             :maps_syntax,
             :ops,
             :otp_10302,
             :otp_13662,
             :otp_8238,
             :otp_8522,
             :otp_8567,
             :otp_8664,
             :otp_9147,
             :pr_1014,
             :receive_after,
             :recs,
             :try_catch
           ]},
          {"starts another node, which the client can't do", [:otp_10820]}
        ] ++
          from_otp(29, [
            {"compiles a file, and the client doesn't have the compiler", [:native_records]}
          ]),
      own_process: true
    )
  end
end
