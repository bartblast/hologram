defmodule Hologram.Conformance.ERTS.BinarySuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "binary_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "binary_SUITE"}, tmp_dir,
      # unaligned_order calls operators by a name known only at run time.
      called: [:erlang],
      # deep builds and encodes terms nested 1,000,000 levels deep, which can take longer than the
      # default limit. external_size and large take over half of it.
      case_timeout: 50_000,
      failing:
        [
          {"asks for all the processes, which the client can't do yet (#2312)", [:term_to_iovec]},
          {"needs a port, and the client has none", [:bad_terms, :ordering, :terms]},
          {"look for files of the suite, which a case can't do until it runs in its own process " <>
             "(#2996), and past that need the files, which the page doesn't have",
           [:more_bad_terms, :otp_8180]},
          {"wait for a message, which a case can't do until it runs in its own process (#2996)",
           [:error_after_yield, :gc_test, :sub_bin_copy]},
          {"waits for a message, which a case can't do until it runs in its own process " <>
             "(#2996), and past that needs a port, and the client has none", [:copy_terms]},
          {"starts another node, which the client can't do",
           [:bad_binary_to_term_2, :cmp_old_impl, :local_ext, :t2b_deterministic]}
        ] ++
          from_otp("28.5.0.6", [
            {"uses up reductions with bump_reductions/1, which the client doesn't have yet (#2311)",
             [:binary_to_term_trap_crash]}
          ]),
      not_run: [
        {"spawns a process that converts lists of 2 million items up to 1,000 times, " <>
           "which blocks the page until the client can preempt it (#2311)", [:trapping]}
      ]
    )
  end
end
