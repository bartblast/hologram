defmodule Hologram.Conformance.ERTS.CodeSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "code_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "code_SUITE"}, tmp_dir,
      failing:
        [
          {"need a source file, which the page doesn't have, and compile it, which the client " <>
             "can't do yet (#3298)", [:get_chunk, :module_md5]},
          {"need a source file, which the page doesn't have, and compile it (#3298) and load the " <>
             "code (#3297), which the client can't do yet",
           [
             :check_process_code_signal_order,
             :external_fun,
             :false_dependency,
             :fun_confusion,
             :many_purges,
             :multi_proc_purge,
             :new_binary_types,
             :t_check_old_code,
             :t_copy_literals,
             :versions
           ]},
          {"compiles code (#3298) and loads it (#3297) and limits a process's heap (#2710), which " <>
             "the client can't do yet", [:max_heap_size]},
          {"runs a C function on a dirty scheduler, which the client doesn't have",
           [:check_process_code_dirty_exec_proc]},
          {"read a source file (#1532), compile it (#3298) and load the code (#3297), which the " <>
             "client can't do yet, and past that send messages to the BEAM's purger " <>
             "process, which the client doesn't have",
           [
             :call_purged_fun_code_altered,
             :call_purged_fun_code_gone,
             :call_purged_fun_code_there
           ]},
          {"needs the folder that Common Test gives a case for its files, which the page " <>
             "doesn't have, and past that sends messages to the BEAM's purger process, which " <>
             "the client doesn't have", [:call_purged_fun_code_reload]},
          {"read a source file (#1532), compile it (#3298) and load the code (#3297), which the " <>
             "client can't do yet, and past that use the BEAM's internal state of a heap or " <>
             "a binary, which the client doesn't have",
           [:constant_pools, :constant_refc_binaries]},
          {"compiles code (#3298) and loads it (#3297), which the client can't do yet",
           [:t_copy_literals_frags]},
          {"loads a BEAM file, which the client can't do yet (#3297)", [:literal_leak]},
          {"needs the folder that Common Test gives a case for its files, which the page " <>
             "doesn't have, and past that compiles a source file (#3298) and loads the code " <>
             "(#3297), which the client can't do yet", [:call_fun_before_load]},
          {"needs a source file, which the page doesn't have, and past that writes one " <>
             "(#3180), compiles it (#3298) and loads the code (#3297), which the client can't do " <>
             "yet", [:erl_544]},
          {"starts another node, which the client can't do", [:fake_literals]}
        ] ++
          before_otp(29, [
            {"loads BEAM files, which the client can't do yet (#3297)", [:bad_beam_file]}
          ]) ++
          from_otp(29, [
            {"loads BEAM files, which the client can't do yet (#3297), and past that " <>
               "starts another node, which it can't do at all", [:bad_beam_file]},
            {"loads a NIF, which the client can't do", [:code_permission_gc]}
          ]),
      not_run:
        from_otp(29, [
          {"waits up to 10 seconds for processes that the BEAM suspends on its lock for loading " <>
             "code, which the client doesn't have", [:code_permission]}
        ])
    )
  end
end
