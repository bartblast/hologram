defmodule Hologram.Conformance.ERTS.CodeSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "code_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "code_SUITE"}, tmp_dir,
      failing:
        [
          {"need a source file, which the page doesn't have, and past that compile it, which the " <>
             "client can't do yet (#2330)", [:get_chunk, :module_md5]},
          {"need a source file, which the page doesn't have, and past that compile it and load " <>
             "the code, which the client can't do yet (#2330)",
           [
             :check_process_code_signal_order,
             :erl_544,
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
          {"compiles code and loads it (#2330) and limits a process's heap (#2710), which the " <>
             "client can't do yet", [:max_heap_size]},
          {"runs a C function on a dirty scheduler, which the client doesn't have",
           [:check_process_code_dirty_exec_proc]},
          {"need a source file, which the page doesn't have, and past that compile it and load " <>
             "the code, which the client can't do yet (#2330), and send messages to the BEAM's " <>
             "purger process, which it doesn't have",
           [
             :call_purged_fun_code_altered,
             :call_purged_fun_code_gone,
             :call_purged_fun_code_there
           ]},
          {"adds a folder to the code path, which the client doesn't have, and past that compiles " <>
             "a source file and loads the code, which it can't do yet (#2330), and sends messages " <>
             "to the BEAM's purger process, which it doesn't have",
           [:call_purged_fun_code_reload]},
          {"need a source file, which the page doesn't have, and past that compile it and load " <>
             "the code, which the client can't do yet (#2330), and use the BEAM's internal state " <>
             "of a heap or a binary, which it doesn't have",
           [:constant_pools, :constant_refc_binaries]},
          {"compiles code and loads it, which the client can't do yet (#2330)",
           [:t_copy_literals_frags]},
          {"loads a BEAM file, which the client can't do yet (#2330)", [:literal_leak]},
          {"adds a folder to the code path, which the client doesn't have, and past that compiles " <>
             "a source file and loads the code, which it can't do yet (#2330)",
           [:call_fun_before_load]},
          {"starts another node, which the client can't do", [:fake_literals]}
        ] ++
          before_otp(29, [
            {"loads BEAM files, which the client can't do yet (#2330)", [:bad_beam_file]}
          ]) ++
          from_otp(29, [
            {"loads BEAM files, which the client can't do yet (#2330), and past that " <>
               "starts another node, which it can't do at all", [:bad_beam_file]},
            {"loads a NIF, which the client can't do", [:code_permission_gc]}
          ]),
      not_run:
        from_otp(29, [
          {"waits for processes that the BEAM suspends on its lock for loading code, which the " <>
             "client doesn't have", [:code_permission]}
        ]),
      own_process: true
    )
  end
end
