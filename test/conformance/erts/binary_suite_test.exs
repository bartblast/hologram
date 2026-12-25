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
          {"expects an atom that doesn't exist to be refused, which the client doesn't do yet (#2571)",
           [:safe_binary_to_term2]},
          {"needs a port, and the client has none", [:ordering]},
          {"needs a port, and the client has none, and past that spawns a process, which the " <>
             "client can't do yet (#2304)", [:bad_terms, :terms]},
          {"overflows the browser's stack until compiled code can pause (#2304), and past that starts " <>
             "another node, which the client can't do", [:t2b_deterministic]},
          {"reads files, which the client can't do yet (#1532)", [:more_bad_terms, :otp_8180]},
          {"sets a process flag, which the client can't do until compiled code can pause (#2304)",
           [:otp_6817]},
          {"spawns a process, which the client can't do yet (#2304)",
           [:error_after_yield, :gc_test, :sub_bin_copy, :trapping]},
          {"spawns a process, which the client can't do yet (#2304), and past that needs a port, " <>
             "and the client has none", [:copy_terms]},
          {"starts another node, which the client can't do",
           [:bad_binary_to_term_2, :cmp_old_impl, :local_ext]}
        ] ++
          from_otp("28.5.0.6", [
            {"uses up reductions with bump_reductions/1, which the client doesn't have yet (#2311)",
             [:binary_to_term_trap_crash]}
          ])
    )
  end
end
