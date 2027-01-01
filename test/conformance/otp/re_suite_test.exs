defmodule Hologram.Conformance.OTP.ReSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "re_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "re_SUITE"}, tmp_dir,
      # error_info calls the functions of re by a module name known only at run time.
      called: [:re],
      # re_infinite_loop reaches the match limit four times, which takes longer than the default limit.
      case_timeout: 50_000,
      failing: [
        {"need files of the suite, which the page doesn't have", [:old_pcre1, :pcre2]},
        {"expects a binary built by a comprehension to have no spare room in memory, and the " <>
           "client keeps some", [:sub_binaries]},
        {"traces calls, which the client can't do yet (#2329)", [:yield_on_subject_validation]}
      ],
      not_run: [
        # TODO: in #2311, take this case off this list, so that it runs again.
        {"kills a process that runs a slow regex on a string of 600,000 characters, which blocks " <>
           "the page until the client can preempt it (#2311)", [:kill_yielding]}
      ]
    )
  end
end
