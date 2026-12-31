defmodule Hologram.Conformance.OTP.EtsSuiteTest do
  use Hologram.Test.StdlibCase, async: false, ci_job: :slow

  # All the cases together take several minutes, and one that hangs runs again in a new browser, so
  # it takes twice its case_timeout.
  @tag timeout: 1_200_000
  test "ets_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:otp, "ets_SUITE"}, tmp_dir,
      called: [:ets],
      # heavy_concurrent can take over a minute and a half, and longer on CI.
      case_timeout: 180_000,
      failing:
        [
          {"makes a directory (#3180) and opens a file (#3184), which the client can't do yet",
           [:match_heavy]},
          {"need the suite's private folder, which the page doesn't have, delete files (#3180) and " <>
             "open them (#3184), which the client can't do yet, and start the Dets or disk_log " <>
             "server under a supervisor of the kernel app, which doesn't run on the client",
           [
             :bad_table,
             :badfile,
             :t_ets_dets,
             :tab2file,
             :tab2file2,
             :tabfile_ext1,
             :tabfile_ext2,
             :tabfile_ext3,
             :tabfile_ext4
           ]},
          {"trace processes or calls, which the client can't do yet (#2329)",
           [
             :exit_large_table_owner,
             :exit_many_large_table_owner,
             :exit_many_many_tables_owner,
             :exit_many_tables_owner,
             :insert_trap_delete,
             :insert_trap_rename,
             :t_delete_all_objects_trap,
             :t_match_spec_run
           ]},
          {"ask for the priority of a process with process_info/2, which the client can't do yet " <>
             "(#2312), and past that trace the process, which it can't do yet either (#2329)",
           [:delete_large_tab, :select_mbuf_trapping]},
          {"asks for the binaries of a process with process_info/2, which the client can't do yet " <>
             "(#2312)", [:types]},
          {"expects the addresses and the reference counts of the binaries in a table, which the " <>
             "client doesn't have", [:info]},
          {"expect the memory the BEAM's own tables take", [:memory, :write_concurrency]},
          {"expects a hash table to grow with its objects, but the client has no buckets, and " <>
             "ets:info/2 always gives 256 of them", [:smp_insert]},
          {"expects a reference that only a deleted object held to be garbage collected, which the " <>
             "client can't tell", [:compress_magic_ref]},
          {"starts another node, which the client can't do",
           [:test_delete_table_while_size_snapshot]},
          {"needs names that collide in the BEAM's own table of names", [:meta_wb]}
        ] ++
          before_otp(29, [
            {"expect a default object that is no tuple or is too small to be ignored when the key " <>
               "exists, but the client rejects it on every version, as OTP 29 does",
             [:update_counter_with_default_bad_default, :update_element_default]},
            {"expects no cause in the error for a default object that isn't a tuple, but the " <>
               "client gives one on every version, as OTP 29 does", [:error_info]}
          ]) ++
          from_otp(29, [
            {"asks the code server, which the client doesn't have (#2318), for the module's docs, " <>
               "and past that needs its BEAM file, which the browser doesn't have", [:doctests]}
          ]),
      not_run:
        [
          {"loop without waiting for a message, which blocks the other processes of the case until " <>
             "the client can preempt the loop (#2311)",
           [
             :delete_unfix_race,
             :ets_all,
             :info_binary_stress,
             :info_whereis_busy,
             :smp_ordered_iteration,
             :smp_select_replace,
             :test_throughput_benchmark
           ]},
          {"loops without waiting for a message, which blocks the other processes of the case until " <>
             "the client can preempt the loop (#2311), and past that asks for the BEAM's next pid",
           [:heir]},
          {"passes or fails by the cases that ran before it, since it expects two keys of a bag in " <>
             "the order the BEAM's own hash gives them, and the client's hash of an atom depends " <>
             "on which atoms it hashed before", [:match2]},
          {"passes only now and then, since it wants a match to take less than a hundredth of " <>
             "another one, which is close to the 0.1 ms step of the browser's clock",
           [:partly_bound]},
          {"do too much work for the time limit",
           [
             :heavy_lookup_element,
             :t_insert_list_delete_parallel,
             :t_insert_list_delete_set
           ]}
        ] ++
          from_otp(29, [
            {"loops without waiting for a message, which blocks the other processes of the case " <>
               "until the client can preempt the loop (#2311)", [:racy_rename]}
          ]),
      own_process: true
    )
  end
end
