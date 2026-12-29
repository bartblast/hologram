defmodule Hologram.Conformance.OTP.ReSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "re_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "re_SUITE"}, tmp_dir,
      # error_info calls the functions of re by a module name known only at run time.
      called: [:re],
      # re_infinite_loop reaches the match limit four times, which takes longer than the default limit.
      case_timeout: 50_000,
      failing: [
        {"reads files of the suite, which the client can't do yet (#1532)", [:old_pcre1, :pcre2]},
        {"runs the regexes of PCRE2's own tests, and the client gets some of them wrong: ones " <>
           "with group references (#2759), conditions (#2760), backtracking verbs (#2761), " <>
           "repeated or optional groups (#2762) or extended character classes (#2766)",
         [:replace_autogen, :split_autogen]},
        {"nests groups deeper than the server allows, and the client compiles them or overflows " <>
           "the browser's stack (#2910)", [:pcre_compile_workspace_overflow]},
        {"expects a match that depends on PCRE2's start optimizations, which the client doesn't " <>
           "have (#2761)", [:opt_no_start_optimize]},
        {"\\w matches only ASCII characters on the client, even with the ucp option (#1825)",
         [:opt_ucp]},
        {"expects a binary built by a comprehension to have no spare room in memory, and the " <>
           "client keeps some", [:sub_binaries]},
        {"spawns a process, which the client can't do yet (#2304)", [:kill_yielding]},
        {"spawns a process, which the client can't do yet (#2304), and past that traces it, which " <>
           "it can't do yet either (#2329)", [:yield_on_subject_validation]}
      ]
    )
  end
end
