defmodule Hologram.Conformance.ERTS.BinarySuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "binary_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "binary_SUITE"}, tmp_dir,
      # unaligned_order calls operators by a name known only at run time.
      called: [:erlang],
      # deep builds and encodes terms nested 1,000,000 levels deep, which can take longer than the
      # default limit. external_size and large take over half of it.
      case_timeout: 50_000,
      failing: [
        {"asks for all the processes, which the client can't do yet (#2312)", [:term_to_iovec]},
        {"needs a port, and the client has none", [:bad_terms, :copy_terms, :ordering, :terms]},
        {"reads files, which the client can't do yet (#1532)", [:more_bad_terms, :otp_8180]},
        {"reads a process's binaries with process_info/2, which the client can't do yet " <>
           "(#2312)", [:gc_test]},
        {"traces a process, which the client can't do yet (#2329)", [:error_after_yield]},
        {"starts another node, which the client can't do",
         [:bad_binary_to_term_2, :local_ext, :t2b_deterministic]}
      ],
      not_run: [
        {"asks Common Test's group leader for the folder of an older OTP and waits for an answer, " <>
           "which never comes, since the page has no Common Test, and past that starts another " <>
           "node, which the client can't do", [:cmp_old_impl]},
        {"spawns a process that converts lists of 2 million items up to 1,000 times, " <>
           "which blocks the page until the client can preempt it (#2311)", [:trapping]}
      ]
    )
  end
end
