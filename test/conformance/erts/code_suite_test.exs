defmodule Hologram.Conformance.ERTS.CodeSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "code_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "code_SUITE"}, tmp_dir,
      failing:
        [
          {"wait for a message, which a case can't do until it runs in its own process " <>
             "(#2996), and past that need a source file, which the page doesn't have, and " <>
             "compile it, which the client can't do yet (#2330)", [:get_chunk, :module_md5]},
          {"wait for a message, which a case can't do until it runs in its own process " <>
             "(#2996), and past that need a source file, which the page doesn't have, and " <>
             "compile it and load the code, which the client can't do yet (#2330)",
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
          {"waits for a message, which a case can't do until it runs in its own process " <>
             "(#2996), and past that compiles code and loads it (#2330) and limits a " <>
             "process's heap (#2710), which the client can't do yet", [:max_heap_size]},
          {"waits for a message, which a case can't do until it runs in its own process " <>
             "(#2996), and past that runs a C function on a dirty scheduler, which the client " <>
             "doesn't have", [:check_process_code_dirty_exec_proc]},
          {"wait for a message, which a case can't do until it runs in its own process " <>
             "(#2996), and past that send messages to the BEAM's purger process, " <>
             "which the client doesn't have",
           [
             :call_purged_fun_code_altered,
             :call_purged_fun_code_gone,
             :call_purged_fun_code_there
           ]},
          {"needs the folder that Common Test gives a case for its files, which the page " <>
             "doesn't have, and past that sends messages to the BEAM's purger process, which " <>
             "the client doesn't have", [:call_purged_fun_code_reload]},
          {"wait for a message, which a case can't do until it runs in its own process " <>
             "(#2996), and past that use the BEAM's internal state of a heap or a " <>
             "binary, which the client doesn't have", [:constant_pools, :constant_refc_binaries]},
          {"waits for a message, which a case can't do until it runs in its own process " <>
             "(#2996), and past that compiles code and loads it (#2330), which the client " <>
             "can't do yet", [:t_copy_literals_frags]},
          {"loads a BEAM file, which the client can't do yet (#2330)", [:literal_leak]},
          {"needs the folder that Common Test gives a case for its files, which the page " <>
             "doesn't have, and past that compiles a source file and loads the code, which the " <>
             "client can't do yet (#2330)", [:call_fun_before_load]},
          {"needs a source file, which the page doesn't have, and past that writes one " <>
             "(#3180), compiles it and loads the code (#2330), which the client can't do yet",
           [:erl_544]},
          {"starts another node, which the client can't do", [:fake_literals]}
        ] ++
          before_otp(29, [
            {"loads BEAM files, which the client can't do yet (#2330)", [:bad_beam_file]}
          ]) ++
          from_otp(29, [
            {"loads BEAM files, which the client can't do yet (#2330), and past that " <>
               "starts another node, which it can't do at all", [:bad_beam_file]},
            {"loads a NIF, which the client can't do", [:code_permission_gc]},
            {"waits for a message, which a case can't do until it runs in its own process " <>
               "(#2996), and past that waits for processes that the BEAM suspends on its lock " <>
               "for loading code, which the client doesn't have", [:code_permission]}
          ])
    )
  end
end
