defmodule Hologram.Conformance.ERTS.HashSuiteTest do
  use Hologram.Test.StdlibCase, async: false, ci_job: :slow_1

  # A case that hangs runs again in a new browser, so it takes twice its case_timeout. Without room
  # for that, the test would time out before it can name the case.
  @tag timeout: 1_200_000
  test "hash_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "hash_SUITE"}, tmp_dir,
      # md5_large, which is new in OTP 29, hashes 512 MB and 4 GB, which takes almost 2 minutes, and
      # longer on CI.
      case_timeout: 300_000,
      failing:
        [
          {"waits for a message, which a case can't do until it runs in its own process (#2996)",
           [:test_phash2_10MB_plus_bin]},
          {"get a config Common Test refuses in one of their groups, and in the other wait for " <>
             "a message, which a case can't do until it runs in its own process (#2996)",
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
           ]}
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
          from_otp("28.5.0.6", [
            {"skips itself without memsup, which the client doesn't have", [:test_iovblockhash]}
          ])
    )
  end
end
