defmodule Hologram.Conformance.ERTS.HashSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "hash_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "hash_SUITE"}, tmp_dir,
      # test_spread hashes long runs of numbers in six forms, which takes over 6 s on a fast machine, so
      # it can take longer than the default limit on a slower one.
      case_timeout: 50_000,
      failing:
        [
          {"asks for the BEAM's memory allocators, and past that sleeps, which the client can't do yet " <>
             "(#2304)", [:test_phash2_10MB_plus_bin]},
          {"gets a config Common Test refuses in one of its groups, and in the other spawns a process " <>
             "and waits for its message, which the client can't do yet (#2304)",
           [
             :test_phash2_deep_list,
             :test_phash2_deep_tiny,
             :test_phash2_deep_tuple,
             :test_phash2_large_map,
             :test_phash2_shallow_long_list,
             :test_phash2_with_42,
             :test_phash2_with_large_bin,
             :test_phash2_with_large_unaligned_sub_binary,
             :test_phash2_with_short_list,
             :test_phash2_with_short_tuple,
             :test_phash2_with_small_unaligned_sub_binary,
             :test_phash2_with_super_large_unaligned_sub_binary,
             :test_phash2_with_tiny_bin,
             :test_phash2_with_tiny_unaligned_sub_binary
           ]},
          {"overflows the browser's stack until compiled code can pause (#2304)", [:otp_5292]}
        ] ++
          from_otp(29, [
            {"asks for the BEAM's own hash of a term with erts_debug:get_internal_state/1, which the " <>
               "client doesn't have", [:test_native_record]},
            {"compares the hashes of native records, which depend on the order the VM made its atoms " <>
               "in, so they differ between VMs too", [:test_phash2]}
          ]),
      not_run:
        [
          {"skips itself without memsup, which the client doesn't have",
           [:test_phash2_4GB_plus_bin]}
        ] ++
          from_otp(29, [
            {"hashes 512 MB and 4 GB, which takes longer than a case may run", [:md5_large]}
          ]) ++
          from_otp("28.5.0.6", [
            {"skips itself without memsup, which the client doesn't have", [:test_iovblockhash]}
          ])
    )
  end
end
