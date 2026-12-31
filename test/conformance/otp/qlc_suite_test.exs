defmodule Hologram.Conformance.OTP.QlcSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "qlc_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "qlc_SUITE"}, tmp_dir,
      called: [:erl_lint, :erl_parse, :erl_scan, :ets, :qlc],
      failing: [
        {"write a file, which the client can't do yet (#3180), and past that compile it, and the " <>
           "client doesn't have the compiler, and load the module's code, which it can't do yet " <>
           "either (#2318)",
         [
           :append,
           :badarg,
           :cache,
           :cursor,
           :eep37,
           :errors,
           :ets,
           :eval,
           :eval_cache,
           :eval_unique,
           :exported_var,
           :filesort,
           :filter,
           :filter_var,
           :fold,
           :forward,
           :fun_clauses,
           :generator_vars,
           :indices,
           :info,
           :join_complex,
           :join_filter,
           :join_lookup,
           :join_merge,
           :join_option,
           :join_sort,
           :keysort,
           :lc,
           :lookup1,
           :lookup2,
           :lookup_rec,
           :nested_info,
           :nested_qlc,
           :nomatch,
           :otp_11758,
           :otp_12946,
           :otp_5195,
           :otp_5644,
           :otp_6038_bug,
           :otp_6562,
           :otp_6590,
           :otp_6673,
           :otp_6674,
           :otp_6964,
           :otp_7114,
           :otp_7232,
           :otp_7552,
           :otp_7714,
           :overridden_bif,
           :pattern,
           :pre_fun,
           :process_dies,
           :single,
           :skip_filters,
           :sort,
           :unused_var
         ]},
        {"needs the suite's private folder, which the page doesn't have, and past that writes a " <>
           "file, which the client can't do yet (#3180), compiles it, and the client doesn't have " <>
           "the compiler, and loads the module's code, which it can't do yet either (#2318)",
         [:cache_list]},
        {"start the Dets server under a supervisor of the kernel app, which doesn't run on the " <>
           "client, and past that write files, which it can't do yet (#3180), compile them, and " <>
           "the client doesn't have the compiler, and load the modules' code, which it can't do " <>
           "yet either (#2318)", [:dets, :manpage, :otp_6359, :otp_7238, :table]},
        {"compiles a file of the suite, which the page doesn't have, and the client doesn't have " <>
           "the compiler, and past that loads the module's code, which the client can't do yet " <>
           "either (#2318)", [:backward]},
        {"needs a node with a name, which the client can't be, and past that writes a file, which " <>
           "it can't do yet (#3180), and starts another node, which it can't do", [:evaluator]}
      ]
    )
  end
end
