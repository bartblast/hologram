defmodule Hologram.Compiler.Bytecode.CodeLoadingTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  @moduletag :tmp_dir

  # The gzipped binary with a changed byte in the middle, and cut there.
  defp damaged_gzip(binary) do
    gzipped = :zlib.gzip(binary)
    middle = div(byte_size(gzipped), 2)
    <<start::binary-size(^middle), byte, rest::binary>> = gzipped

    [<<start::binary, Bitwise.bxor(byte, 0xFF), rest::binary>>, start]
  end

  test "the functions that tell which modules are loaded run like on the BEAM", %{
    tmp_dir: tmp_dir
  } do
    source = """
    -module(code_loading_test_loaded).
    -export([check_old_code/1, is_listed/1, is_preloaded/1, module_loaded/1]).
    check_old_code(Module) -> erlang:check_old_code(Module).
    is_listed(Module) -> length([M || M <- erlang:loaded(), M =:= Module]).
    is_preloaded(Module) -> length([M || M <- erlang:pre_loaded(), M =:= Module]).
    module_loaded(Module) -> erlang:module_loaded(Module).
    """

    modules = [:code_loading_test_loaded, :code_loading_test_missing, :erlang, :lists]

    calls =
      for function <- [:check_old_code, :is_listed, :is_preloaded, :module_loaded],
          module <- modules,
          do: {function, [module]}

    error_calls =
      for function <- [:check_old_code, :module_loaded],
          term <- [1, "lists", [:lists]],
          do: {function, [term]}

    # Set by the code table's script in a build.
    pre_loaded_names = Enum.map(:erlang.pre_loaded(), &Atom.to_string/1)
    setup_js = "ERTS.codeTable.preLoadedNames = #{Jason.encode!(pre_loaded_names)};"

    assert_runs_like_beam(source, calls ++ error_calls, tmp_dir, setup_js: setup_js)
  end

  test ":erlang.delete_module/1 runs like on the BEAM", %{tmp_dir: tmp_dir} do
    source = """
    -module(code_loading_test_delete).
    -export([delete/1]).
    delete(Module) -> erlang:delete_module(Module).
    """

    deleted =
      compile_erlang("""
      -module(code_loading_test_deleted).
      -export([value/0]).
      value() -> 1.
      """)

    on_exit(fn ->
      :code.purge(:code_loading_test_deleted)
      :code.delete(:code_loading_test_deleted)
      :code.purge(:code_loading_test_deleted)
    end)

    calls = [
      delete: [:code_loading_test_deleted],
      delete: [:code_loading_test_missing],
      delete: [1],
      delete: ["lists"]
    ]

    assert_runs_like_beam(source, calls, tmp_dir, other_modules: [deleted])
  end

  test "the functions of code that ask the code server run like on the BEAM", %{tmp_dir: tmp_dir} do
    # file_kind/1 leaves out the file's name, since the client has none.
    source = """
    -module(code_loading_test_code).
    -export([deletes/1, file_kind/1, is_listed/1, is_sticky/1, loads_and_deletes/2, sticks/1]).

    file_kind(Module) ->
      case code:is_loaded(Module) of
        {file, File} when is_atom(File) -> File;
        {file, File} -> is_list(File);
        false -> false
      end.

    is_listed(Module) -> length([M || {M, _} <- code:all_loaded(), M =:= Module]).
    is_sticky(Module) -> code:is_sticky(Module).

    sticks(Module) ->
      Before = code:is_sticky(Module),
      Stuck = {code:stick_mod(Module), code:is_sticky(Module)},
      {Before, Stuck, code:unstick_mod(Module), code:is_sticky(Module)}.

    loads_and_deletes(Module, Binary) ->
      {module, Module} = erlang:load_module(Module, Binary),
      deletes(Module).

    deletes(Module) ->
      Loaded = {erlang:module_loaded(Module), file_kind(Module), is_listed(Module)},
      Deleted = code:delete(Module),
      State = {erlang:check_old_code(Module), erlang:module_loaded(Module)},
      {Loaded, Deleted, State, code:soft_purge(Module), code:purge(Module), erlang:check_old_code(Module)}.
    """

    loaded =
      compile_erlang("""
      -module(code_loading_test_served).
      -export([value/0]).
      value() -> 1.
      """)

    on_exit(fn ->
      :code.purge(:code_loading_test_served)
      :code.delete(:code_loading_test_served)
      :code.purge(:code_loading_test_served)
    end)

    modules = [:code_loading_test_missing, :erlang, :lists]

    # A module that came with the page would stay loaded, so the deleted one is loaded by a call.
    calls =
      for(
        function <- [:file_kind, :is_listed, :is_sticky],
        module <- modules,
        do: {function, [module]}
      ) ++
        [
          loads_and_deletes: [:code_loading_test_served, loaded],
          deletes: [:code_loading_test_missing],
          sticks: [:code_loading_test_code],
          sticks: [:code_loading_test_missing]
        ]

    otp_opts = otp_module_opts([:code, :erlang, :lists])

    # Set by the code table's script in a build.
    pre_loaded_names = Enum.map(:erlang.pre_loaded(), &Atom.to_string/1)

    setup_js = """
    ERTS.codeTable.preLoadedNames = #{Jason.encode!(pre_loaded_names)};
    ERTS.codeTable.stickyNames = ["lists"];
    #{loadable_modules_js([loaded])}
    """

    opts = [
      other_modules: otp_opts[:other_modules],
      ported: otp_opts[:ported],
      setup_js: setup_js
    ]

    assert_runs_like_beam(source, calls, tmp_dir, opts)
  end

  test "the functions that read a BEAM file run like on the BEAM", %{tmp_dir: tmp_dir} do
    source = """
    -module(code_loading_test_beam_file).
    -export([chunk/2, get_chunk/2, gunzip/1, md5/1, module_md5/1]).
    chunk(Binary, Name) -> erts_internal:beamfile_chunk(Binary, Name).
    get_chunk(Binary, Name) -> code:get_chunk(Binary, Name).
    gunzip(Data) -> zlib:gunzip(Data).
    md5(Binary) -> erts_internal:beamfile_module_md5(Binary).
    module_md5(Binary) -> code:module_md5(Binary).
    """

    main = compile_erlang(source)
    with_debug_info = compile_erlang(source, [:debug_info])
    {:lists, lists, _path} = :code.get_object_code(:lists)
    {Access, access, _path} = :code.get_object_code(Access)
    {:code, code, _path} = :code.get_object_code(:code)

    # OTP 28 doesn't count the debug table in the MD5.
    with_debug_table =
      if String.to_integer(System.otp_release()) >= 29,
        do: [compile_erlang(source, [:beam_debug_info])],
        else: []

    files = [main, with_debug_info, lists, access] ++ with_debug_table

    truncated =
      for size <- [0, 4, 11, 12, 20, div(byte_size(main), 2), byte_size(main) - 1],
          do: binary_part(main, 0, size)

    non_binaries = [:abc, 1, [main], <<main::binary, 1::1>>]

    gzipped = [:zlib.gzip(main), :zlib.gzip(lists), :zlib.gzip("garbage")]
    garbage = ["garbage that isn't a BEAM file" | damaged_gzip(main)]
    binaries = [main <> "abc" | files ++ truncated ++ gzipped ++ garbage]
    names = [~c"AtU8", ~c"Code", ~c"Dbgi", ~c"Type", ~c"Nope"]

    calls =
      for(binary <- binaries, function <- [:md5, :module_md5], do: {function, [binary]}) ++
        for binary <- binaries,
            function <- [:chunk, :get_chunk],
            name <- names,
            do: {function, [binary, name]}

    error_calls =
      for(term <- non_binaries, function <- [:md5, :module_md5], do: {function, [term]}) ++
        for(
          term <- non_binaries,
          function <- [:chunk, :get_chunk],
          do: {function, [term, ~c"Code"]}
        ) ++
        for(
          data <- ["", ["ab", 1], :abc, [256], gzipped | gzipped ++ garbage],
          do: {:gunzip, [data]}
        ) ++
        for name <- [:Code, "Code", ~c"Cod", ~c"Codes", [67, 111, 100, 256], [67, 111, 100 | 101]],
            function <- [:chunk, :get_chunk],
            do: {function, [main, name]}

    assert_runs_like_beam(source, calls ++ error_calls, tmp_dir, other_modules: [code])
  end

  test "purging old code and checking processes for it run like on the BEAM", %{tmp_dir: tmp_dir} do
    loaded =
      compile_erlang("""
      -module(code_loading_test_purged).
      -export([
        calls/1, waits/1, tail_applies/1, tail_calls/1, tail_calls_fun/1,
        async_checks/1, checks/1, purges/1, soft_purges/1, tail_checks/1, tail_purges/1, tail_soft_purges/1
      ]).

      waits(Parent) -> Parent ! {ready, self()}, receive stop -> ok end.
      calls(Parent) -> ok = code_loading_test_purge:wait(Parent), ok.
      tail_calls(Parent) -> code_loading_test_purge:wait(Parent).
      tail_applies(Parent) -> {Module, Name, Args} = target(Parent), apply(Module, Name, Args).
      tail_calls_fun(Parent) -> Fun = target_fun(), Fun(Parent).

      target(Parent) -> {code_loading_test_purge, wait, [Parent]}.
      target_fun() -> fun code_loading_test_purge:wait/1.

      checks(Module) ->
        erlang:delete_module(Module),
        {erlang:check_process_code(self(), Module), erts_internal:check_process_code(Module)}.
      async_checks(Module) ->
        erlang:delete_module(Module),
        Async = erlang:check_process_code(self(), Module, [{async, my_id}]),
        {Async, receive {check_process_code, my_id, Result} -> Result end}.
      tail_checks(Module) ->
        erlang:delete_module(Module),
        erlang:check_process_code(self(), Module).
      purges(Module) ->
        erlang:delete_module(Module),
        {erlang:purge_module(Module)}.
      tail_purges(Module) ->
        erlang:delete_module(Module),
        erlang:purge_module(Module).
      soft_purges(Module) ->
        erlang:delete_module(Module),
        {erts_code_purger:soft_purge(Module)}.
      tail_soft_purges(Module) ->
        erlang:delete_module(Module),
        erts_code_purger:soft_purge(Module).
      """)

    # checks_process/2 returns what the checks and purges give while a process runs the given function
    # of the loaded module, and runs/2 what the given function gives, or the reason its process ends
    # with.
    source = """
    -module(code_loading_test_purge).
    -export([checks_process/2, runs/2, wait/1]).

    wait(Parent) -> Parent ! {ready, self()}, receive stop -> ok end.

    checks_process(Binary, Name) ->
      {module, _} = erlang:load_module(code_loading_test_purged, Binary),
      {Pid, Monitor} = spawn_monitor(code_loading_test_purged, Name, [self()]),
      receive {ready, Pid} -> ok end,
      Current = check(Pid),
      Deleted = erlang:delete_module(code_loading_test_purged),
      Old = check(Pid),
      SoftPurged = erts_code_purger:soft_purge(code_loading_test_purged),
      Purged = erts_code_purger:purge(code_loading_test_purged),
      Pid ! stop,
      Reason = down_reason(Monitor),
      {Current, Deleted, Old, SoftPurged, Purged, Reason, erlang:check_old_code(code_loading_test_purged)}.

    runs(Binary, Name) ->
      {module, _} = erlang:load_module(code_loading_test_purged, Binary),
      {_, Monitor} = spawn_monitor(fun() -> exit({result, code_loading_test_purged:Name(code_loading_test_purged)}) end),
      Reason = down_reason(Monitor),
      {Reason, erts_code_purger:purge(code_loading_test_purged)}.

    down_reason(Monitor) -> receive {'DOWN', Monitor, process, _, Reason} -> Reason end.

    check(Pid) ->
      Async = erlang:check_process_code(Pid, code_loading_test_purged, [{async, my_id}]),
      Result = receive {check_process_code, my_id, Answer} -> Answer end,
      {erlang:check_process_code(Pid, code_loading_test_purged), Async, Result}.
    """

    on_exit(fn ->
      :code.purge(:code_loading_test_purged)
      :code.delete(:code_loading_test_purged)
      :code.purge(:code_loading_test_purged)
    end)

    calls =
      for {runner, names} <- [
            checks_process: [:calls, :tail_applies, :tail_calls, :tail_calls_fun, :waits],
            runs: [
              :async_checks,
              :checks,
              :purges,
              :soft_purges,
              :tail_checks,
              :tail_purges,
              :tail_soft_purges
            ]
          ],
          name <- names,
          do: {runner, [loaded, name]}

    main = compile_erlang(source)
    beam_results = run_beam(main, calls)

    erlang_opts = otp_module_opts([:erlang, :erts_internal])

    for stacktraces? <- [true, false] do
      opts = [
        pausable: :all,
        setup_js:
          loadable_modules_js([loaded],
            pausable_mfas: [{:code_loading_test_purge, :wait, 1}],
            stacktraces?: stacktraces?
          ),
        stacktraces: stacktraces?,
        stacktraces?: stacktraces?
      ]

      assert run_js(main, calls, tmp_dir, opts ++ erlang_opts) == beam_results
    end
  end

  # The BEAM runs the same calls with all processes on its one node.
  test "checking a process of another thread for old code runs like on the BEAM", %{
    tmp_dir: tmp_dir
  } do
    loaded =
      compile_erlang("""
      -module(code_loading_test_other_thread_loaded).
      -export([waits/0]).
      waits() -> receive stop -> ok end.
      """)

    source = """
    -module(code_loading_test_other_thread).
    -export([check/2, close/0]).

    check(Runtime, Binary) ->
      Module = code_loading_test_other_thread_loaded,
      {module, Module} = erlang:load_module(Module, Binary),
      case Runtime of
        beam -> ok;
        js -> bytecode_runner_js:pick_other_thread()
      end,
      {Pid, Monitor} = spawn_monitor(Module, waits, []),
      Current = checks(Pid, Module),
      true = erlang:delete_module(Module),
      Old = checks(Pid, Module),
      Other = checks(Pid, nosuch_hologram),
      Pid ! stop,
      receive {'DOWN', Monitor, process, Pid, normal} -> ok end,
      Ended = checks(Pid, Module),
      erts_code_purger:purge(Module),
      {Current, Old, Other, Ended, receive Message -> Message after 0 -> none end}.

    close() -> bytecode_runner_js:close_other_thread().

    checks(Pid, Module) ->
      Async = erlang:check_process_code(Pid, Module, [{async, 1}, {async, {id, 2}}]),
      Result = receive {check_process_code, {id, 2}, Answer} -> Answer end,
      {erlang:check_process_code(Pid, Module),
       erlang:check_process_code(Pid, Module, [{allow_gc, false}]), Async, Result}.
    """

    on_exit(fn ->
      :code.purge(:code_loading_test_other_thread_loaded)
      :code.delete(:code_loading_test_other_thread_loaded)
      :code.purge(:code_loading_test_other_thread_loaded)
    end)

    main = compile_erlang(source)
    no = {false, false, :async, false}
    expected = {:ok, {no, {true, true, :async, true}, no, no, :none}}

    assert run_beam(main, [{:check, [:beam, loaded]}]) == [expected]

    opts = [
      pausable: :all,
      setup_js: loadable_modules_js([loaded]) <> other_thread_js()
    ]

    js_calls = [check: [:js, loaded], close: []]
    otp_opts = otp_module_opts([:erlang, :erts_internal])

    assert run_js(main, js_calls, tmp_dir, opts ++ otp_opts) == [expected, {:ok, :ok}]
  end

  # A call from JS can't wait for the other thread. Nothing keeps the BEAM from waiting, so it has no such case.
  test "checking a process of another thread in code that can't wait raises, except with the async option",
       %{tmp_dir: tmp_dir} do
    source = """
    -module(code_loading_test_cant_wait).
    -export([check/2, close/0, f/1]).
    close() -> bytecode_runner_js:close_other_thread().

    f(Kind) ->
      bytecode_runner_js:pick_other_thread(),
      Pid = spawn(fun() -> receive stop -> ok end end),
      Result = code_loading_test_js:check(Kind, Pid),
      {Result, receive {check_process_code, Id, Answer} -> {is_reference(Id) orelse Id, Answer} end}.

    check(two, Pid) -> reason(fun() -> erlang:check_process_code(Pid, lists) end);
    check(three, Pid) -> reason(fun() -> erlang:check_process_code(Pid, lists, []) end);
    check(async, Pid) -> erlang:check_process_code(Pid, lists, [{async, my_id}]).

    reason(Fun) -> try Fun() catch error:Reason -> Reason end.
    """

    check_js = """
    Interpreter.defineErlangFunction("code_loading_test_js", "check", 2, (kind, pid) =>
      Erlang_Code_Loading_Test_Cant_Wait["check/2"](kind, pid),
    );
    """

    opts = [pausable: :all, setup_js: other_thread_js() <> check_js]
    otp_opts = otp_module_opts([:erlang, :erts_internal])
    calls = [f: [:two], f: [:three], f: [:async], close: []]

    # The answer comes after the error too.
    assert [
             {:ok, {%Hologram.MisuseError{message: message}, {true, false}}},
             {:ok, {:badarg, {true, false}}},
             {:ok, {:async, {:my_id, false}}},
             {:ok, :ok}
           ] = run_js(compile_erlang(source), calls, tmp_dir, opts ++ otp_opts)

    assert message =~ "can't wait for a message here"
  end

  describe "loading modules at run time" do
    @loaded_modules [:code_loading_test_new, :code_loading_test_other]

    @new :code_loading_test_new
    @other :code_loading_test_other

    setup do
      on_exit(fn ->
        for module <- @loaded_modules do
          :code.purge(module)
          :code.delete(module)
          :code.purge(module)
        end
      end)
    end

    # Runs the calls with the real functions of code and erlang, on compiled code that can load the
    # given BEAM files. The source has to get the names of the loaded modules as arguments: a module it
    # calls by a fixed name counts as one that came with the page, which stays when it's deleted.
    defp assert_loads_like_beam(source, calls, binaries, tmp_dir) do
      opts =
        [:code, :erlang, :lists]
        |> otp_module_opts()
        |> Keyword.put(:setup_js, loadable_modules_js(binaries))

      assert_runs_like_beam(source, calls, tmp_dir, opts)
    end

    # Like assert_loads_like_beam/4, for calls that wait for messages, which only pausable code can.
    defp assert_waits_like_beam(source, calls, binaries, tmp_dir) do
      main = compile_erlang(source)
      setup_js = loadable_modules_js(binaries)
      opts = otp_module_opts([:code, :erlang, :lists]) ++ [pausable: :all, setup_js: setup_js]

      assert run_js(main, calls, tmp_dir, opts) == run_beam(main, calls)
    end

    defp version(number, module \\ @new, extra \\ "") do
      compile_erlang("""
      -module(#{module}).
      -export([value/0]).
      #{extra}
      value() -> #{number}.
      """)
    end

    @tag :capture_log
    test "a new module, a module that's loaded and files that can't be loaded", %{
      tmp_dir: tmp_dir
    } do
      source = """
      -module(code_loading_test_loads).
      -export([binary/3, functions/3, module/2, prepares/2, replaces/3, sticky/2]).

      unload(Module) -> code:purge(Module), code:delete(Module), code:purge(Module).

      binary(Module, File, Binary) ->
        unload(Module),
        {code:load_binary(Module, File, Binary), code:is_loaded(Module), value(Module)}.

      module(Module, Binary) ->
        unload(Module),
        {erlang:load_module(Module, Binary), value(Module)}.

      prepares(Module, Binary) ->
        case erlang:prepare_loading(Module, Binary) of
          Prepared when is_reference(Prepared) -> erlang:has_prepared_code_on_load(Prepared);
          Error -> Error
        end.

      replaces(Module, Binary1, Binary2) ->
        {module, Module} = module_only(Module, Binary1),
        Fun = fun Module:value/0,
        First = {value(Module), erlang:check_old_code(Module)},
        {module, Module} = erlang:load_module(Module, Binary2),
        Second = {value(Module), Fun(), erlang:check_old_code(Module)},
        NotPurged = erlang:load_module(Module, Binary1),
        Third = {code:load_binary(Module, "third.beam", Binary1), value(Module)},
        {First, Second, NotPurged, Third, erlang:check_old_code(Module), code:purge(Module)}.

      module_only(Module, Binary) -> unload(Module), erlang:load_module(Module, Binary).

      functions(Module, Binary1, Binary2) ->
        {module, Module} = module_only(Module, Binary1),
        First = {exported(Module), Module:dropped(), exports(Module)},
        {module, Module} = erlang:load_module(Module, Binary2),
        Dropped = try Module:dropped() catch error:Reason -> Reason end,
        {First, exported(Module), Dropped, exports(Module)}.

      exported(Module) -> erlang:function_exported(Module, dropped, 0).
      exports(Module) -> lists:sort(Module:module_info(exports)).

      sticky(Module, Binary) ->
        {module, Module} = module_only(Module, Binary),
        true = code:stick_mod(Module),
        Stuck = {code:load_binary(Module, "sticky.beam", Binary), code:delete(Module)},
        true = code:unstick_mod(Module),
        {Stuck, code:load_binary(Module, "sticky.beam", Binary)}.

      value(Module) -> try Module:value() catch error:Reason -> Reason end.
      """

      first = version(1)
      second = version(2)

      with_function =
        version(1, @new, "-export([dropped/0]).\ndropped() -> dropped.")

      files = [first, second, with_function, version(1, @other)]
      truncated = binary_part(first, 0, byte_size(first) - 8)

      calls = [
        binary: [@new, ~c"new.beam", first],
        binary: [@new, :new_file, first],
        binary: [@new, "new.beam", first],
        binary: [@new, ~c"new.beam", "garbage"],
        binary: [@new, ~c"new.beam", truncated],
        binary: [@other, ~c"other.beam", first],
        binary: [@new, ~c"new.beam", :not_a_binary],
        binary: ["new", ~c"new.beam", first],
        module: [@new, first],
        module: [@new, ""],
        module: [@other, first],
        prepares: [@new, first],
        prepares: [@other, first],
        prepares: [@new, "garbage"],
        prepares: [@new, :not_a_binary],
        prepares: ["new", first],
        prepares: [@new, <<first::binary, 1::1>>],
        replaces: [@new, first, second],
        functions: [@new, with_function, second],
        sticky: [@new, first]
      ]

      gzip_calls =
        for binary <- [:zlib.gzip(first), :zlib.gzip("garbage") | damaged_gzip(first)],
            call <- [
              binary: [@new, ~c"new.beam", binary],
              module: [@new, binary],
              prepares: [@new, binary]
            ],
            do: call

      assert_loads_like_beam(source, calls ++ gzip_calls, files, tmp_dir)
    end

    test "a second version while a process runs the first one", %{tmp_dir: tmp_dir} do
      source = """
      -module(code_loading_test_upgrades).
      -export([runs_old/2, runs_twice_old/2]).

      load(Binary) -> {module, _} = erlang:load_module(code_loading_test_new, Binary).

      start(Binary) ->
        code:purge(code_loading_test_new),
        code:delete(code_loading_test_new),
        code:purge(code_loading_test_new),
        load(Binary),
        spawn_monitor(code_loading_test_new, loop, [1]).

      ask(Pid, Request) ->
        Pid ! {Request, self()},
        receive {answer, Answer} -> Answer; {'DOWN', _, process, Pid, Reason} -> {down, Reason} end.

      runs_old(Binary1, Binary2) ->
        {Pid, _} = start(Binary1),
        Before = {ask(Pid, version), ask(Pid, helper), ask(Pid, 'fun')},
        load(Binary2),
        Old = {ask(Pid, version), ask(Pid, helper), ask(Pid, 'fun')},
        SoftPurged = erts_code_purger:soft_purge(code_loading_test_new),
        Upgraded = {ask(Pid, upgrade), ask(Pid, version), ask(Pid, helper), ask(Pid, 'fun')},
        Purged = code:purge(code_loading_test_new),
        {Before, Old, SoftPurged, Upgraded, Purged, ask(Pid, version), ask(Pid, stop)}.

      runs_twice_old(Binary1, Binary2) ->
        {Pid, _} = start(Binary1),
        {1, 1} = ask(Pid, version),
        load(Binary2),
        {code:load_binary(code_loading_test_new, "new.beam", Binary1), ask(Pid, version)}.
      """

      [first, second] =
        for number <- [1, 2] do
          compile_erlang("""
          -module(code_loading_test_new).
          -export([loop/1]).
          loop(State) ->
            receive
              {version, From} -> From ! {answer, {#{number}, State}}, loop(State + 1);
              {helper, From} -> From ! {answer, helper(State)}, loop(State);
              {'fun', From} -> From ! {answer, (fun(Term) -> {#{number}, Term} end)(State)}, loop(State);
              {upgrade, From} -> From ! {answer, upgrading}, code_loading_test_new:loop(State);
              {stop, From} -> From ! {answer, stopped}
            end.
          helper(State) -> {helper_#{number}, State}.
          """)
        end

      calls = [runs_old: [first, second], runs_twice_old: [first, second]]

      assert_waits_like_beam(source, calls, [first, second], tmp_dir)
    end

    @tag :capture_log
    test "modules with an on_load function", %{tmp_dir: tmp_dir} do
      source = """
      -module(code_loading_test_on_load).
      -export([fails/3, loads/2]).

      unload(Module) -> code:purge(Module), code:delete(Module), code:purge(Module).
      load(Module, Binary) -> code:load_binary(Module, "new.beam", Binary).
      value(Module) -> erlang:module_loaded(Module) andalso Module:value().

      loads(Module, Binary) ->
        unload(Module),
        {load(Module, Binary), value(Module), erlang:module_loaded(Module)}.

      fails(Module, Binary1, Binary2) ->
        unload(Module),
        {load(Module, Binary1), load(Module, Binary2), value(Module), erlang:check_old_code(Module)}.
      """

      with_on_load = fn number, body ->
        version(number, @new, """
        -on_load(init/0).
        init() -> #{body}.
        """)
      end

      plain = version(1)
      succeeding = with_on_load.(2, "ok")
      calling = with_on_load.(2, "case value() of 2 -> ok end")
      failing = Enum.map(["failed", "error(failed)", "throw(ok)"], &with_on_load.(2, &1))

      # Calls itself, then loads its module, which gives an error while it still runs.
      nesting =
        with_on_load.(2, """
        case put(is_nested, true) of
          true -> ok;
          undefined ->
            ok = erlang:call_on_load_function(#{@new}),
            Result = code:load_binary(#{@new}, "new.beam", #{inspect(plain, binaries: :as_binaries, limit: :infinity)}),
            erase(is_nested),
            {error, deadlock} = Result,
            ok
        end\
        """)

      calls =
        for(binary <- [succeeding, calling, nesting | failing], do: {:loads, [@new, binary]}) ++
          for binary <- [succeeding | failing], do: {:fails, [@new, plain, binary]}

      binaries = [plain, succeeding, calling, nesting | failing]
      assert_loads_like_beam(source, calls, binaries, tmp_dir)
    end

    @tag :capture_log
    test "processes that an on_load function starts", %{tmp_dir: tmp_dir} do
      source = """
      -module(code_loading_test_orphans).
      -export([starts/2, waits/0]).

      waits() -> receive stop -> ok end.

      starts(Binary, Timeout) ->
        register(code_loading_test_parent, self()),
        Result = code:load_binary(code_loading_test_new, "new.beam", Binary),
        unregister(code_loading_test_parent),
        Pid = receive {started, Started} -> Started end,
        Monitor = monitor(process, Pid),
        Ended = receive {'DOWN', Monitor, process, Pid, _} -> ended after Timeout -> running end,
        exit(Pid, kill),
        demonitor(Monitor, [flush]),
        Left = receive Message -> Message after 50 -> none end,
        code:purge(code_loading_test_new),
        code:delete(code_loading_test_new),
        code:purge(code_loading_test_new),
        {Result, Ended, Left}.
      """

      versions =
        for start <- [
              "spawn(fun() -> receive stop -> ok end end)",
              "spawn_link(fun() -> receive stop -> ok end end)",
              "element(1, spawn_monitor(fun() -> receive stop -> ok end end))",
              "spawn(code_loading_test_orphans, waits, [])",
              "spawn_link(code_loading_test_orphans, waits, [])",
              "element(1, spawn_monitor(code_loading_test_orphans, waits, []))"
            ],
            result <- ["ok", "failed", "error(failed)", "exit(normal)", "throw(failed)"] do
          version(1, @new, """
          -on_load(init/0).
          init() -> code_loading_test_parent ! {started, #{start}}, #{result}.
          """)
        end

      calls = for binary <- versions, do: {:starts, [binary, 300]}

      assert_waits_like_beam(source, calls, versions, tmp_dir)
    end

    @tag :capture_log
    test "signals and messages that an on_load function sends to its process", %{tmp_dir: tmp_dir} do
      source = """
      -module(code_loading_test_signals).
      -export([loads/2]).

      loads(Binary, Traps) ->
        process_flag(trap_exit, Traps),
        self() ! before,
        Older = spawn(fun() -> receive stop -> ok end end),
        monitor(process, Older),
        register(code_loading_test_parent, self()),
        register(code_loading_test_older, Older),
        Result = code:load_binary(code_loading_test_new, "new.beam", Binary),
        {trap_exit, Trapping} = process_info(self(), trap_exit),
        process_flag(trap_exit, false),
        unregister(code_loading_test_parent),
        exit(Older, kill),
        Left = [case Message of {'DOWN', _, process, _, Reason} -> {down, Reason}; _ -> Message end
          || Message <- messages()],
        Owned = {whereis(code_loading_test_own), ets:whereis(code_loading_test_table)},
        code:purge(code_loading_test_new),
        code:delete(code_loading_test_new),
        code:purge(code_loading_test_new),
        {Result, Trapping, Left, Owned}.

      messages() -> receive Message -> [Message | messages()] after 50 -> [] end.
      """

      versions =
        for body <- [
              "exit(self(), kill), ok",
              "self() ! hello, receive Message -> hello = Message, ok end",
              "process_flag(trap_exit, true), exit(self(), foo), ok",
              "self() ! hello, ok",
              "code_loading_test_parent ! hello, ok",
              "exit(whereis(code_loading_test_older), foo), ok",
              "register(code_loading_test_own, self()), ok",
              "ets:new(code_loading_test_table, [named_table]), ok",
              "monitor(process, code_loading_test_older, [{tag, my_tag}]), ok",
              # The signal waits for the process to end, since on the BEAM it could come before ok.
              "S = self(), spawn(fun() -> M = monitor(process, S), receive {'DOWN', M, _, _, _} -> exit(S, kill) end end), ok",
              "{Pid, _} = spawn_monitor(fun() -> receive stop -> ok end end), exit(Pid, kill), ok"
            ] do
          version(1, @new, """
          -on_load(init/0).
          init() -> #{body}.
          """)
        end

      calls = for binary <- versions, traps <- [false, true], do: {:loads, [binary, traps]}

      assert_waits_like_beam(source, calls, versions, tmp_dir)
    end

    @tag :capture_log
    test "several modules at once", %{tmp_dir: tmp_dir} do
      source = """
      -module(code_loading_test_several).
      -export([atomic/1, ensures/1, finishes/2, prepares/1]).

      unload() ->
        [begin code:purge(Module), code:delete(Module), code:purge(Module) end
          || Module <- [code_loading_test_new, code_loading_test_other]],
        ok.

      values() -> [value(Module) || Module <- [code_loading_test_new, code_loading_test_other]].
      value(Module) -> try Module:value() catch error:Reason -> Reason end.

      atomic(Modules) ->
        unload(),
        Result = try code:atomic_load(Modules) catch error:Reason -> {error, Reason} end,
        {Result, values()}.

      prepares(Modules) ->
        unload(),
        case code:prepare_loading(Modules) of
          {ok, Prepared} -> {values(), code:finish_loading(Prepared), values()};
          Error -> Error
        end.

      ensures(Modules) -> code:ensure_modules_loaded(Modules).

      finishes(Before, Modules) ->
        unload(),
        [{module, Module} = erlang:load_module(Module, Binary) || {Module, Binary} <- Before],
        Prepared = [erlang:prepare_loading(Module, Binary) || {Module, Binary} <- Modules],
        Result = try erlang:finish_loading(Prepared) catch error:Reason -> {error, Reason} end,
        {Result, values()}.
      """

      new = version(1)
      other = version(2, @other)
      on_load = version(3, @other, "-on_load(init/0).\ninit() -> ok.")

      calls = [
        atomic: [[{@new, ~c"new.beam", new}, {@other, ~c"other.beam", other}]],
        atomic: [[{@new, ~c"new.beam", new}, {@other, ~c"other.beam", on_load}]],
        atomic: [[{@new, ~c"new.beam", new}, {@other, ~c"other.beam", "garbage"}]],
        atomic: [[{@new, ~c"new.beam", new}, {@new, ~c"new.beam", new}]],
        atomic: [[]],
        atomic: [:abc],
        prepares: [[{@new, ~c"new.beam", new}, {@other, ~c"other.beam", other}]],
        prepares: [[{@new, ~c"new.beam", "garbage"}]],
        ensures: [[:erlang, :lists]],
        finishes: [[], [{@new, new}, {@other, other}]],
        finishes: [[], [{@new, new}, {@new, new}]],
        finishes: [[{@new, new}, {@new, new}], [{@new, new}, {@other, other}]],
        finishes: [[], [{@new, new}, {@other, on_load}]],
        finishes: [[], [{@new, "garbage"}]],
        finishes: [[], []]
      ]

      assert_waits_like_beam(source, calls, [new, other, on_load], tmp_dir)
    end

    if String.to_integer(System.otp_release()) >= 29 do
      test "native records of a version that a new one changed or dropped", %{tmp_dir: tmp_dir} do
        source = """
        -module(code_loading_test_records).
        -export([runs/2]).

        load(Binary) -> {module, _} = erlang:load_module(code_loading_test_new, Binary).

        ask(Pid) ->
          Pid ! {create, self()},
          receive {answer, Answer} -> Answer; {'DOWN', _, process, Pid, Reason} -> {down, Reason} end.

        runs(Binary1, Binary2) ->
          code:purge(code_loading_test_new),
          code:delete(code_loading_test_new),
          code:purge(code_loading_test_new),
          load(Binary1),
          {Pid, _} = spawn_monitor(code_loading_test_new, loop, []),
          First = ask(Pid),
          load(Binary2),
          {First, ask(Pid)}.
        """

        body = fn record, value ->
          """
          -module(code_loading_test_new).
          -export([loop/0]).
          #{record}
          loop() -> receive {create, From} -> From ! {answer, #{value}}, loop() end.
          """
        end

        first =
          compile_erlang(
            body.(
              "-record #point{x = 1, y = 2}.",
              "(fun(P) -> {P#point.x, P#point.y} end)(#point{x = 5})"
            )
          )

        changed = compile_erlang(body.("-record #point{z = 3}.", "(#point{})#point.z"))
        dropped = compile_erlang(body.("", "none"))

        calls = [runs: [first, changed], runs: [first, dropped]]

        assert_waits_like_beam(source, calls, [first, changed, dropped], tmp_dir)
      end

      test "records that another module creates of a module whose new version changed, dropped or stopped exporting them",
           %{tmp_dir: tmp_dir} do
        source = """
        -module(code_loading_test_external_records).
        -export([runs/2]).

        load(Binary) -> {module, _} = erlang:load_module(code_loading_test_new, Binary).

        create() ->
          try #code_loading_test_new:point{}
          catch Class:Reason -> {Class, Reason}
          end.

        x(Point) -> Point#code_loading_test_new:point.x.

        runs(Binary1, Binary2) ->
          code:purge(code_loading_test_new),
          code:delete(code_loading_test_new),
          code:purge(code_loading_test_new),
          load(Binary1),
          Former = create(),
          load(Binary2),
          New = create(),
          code:purge(code_loading_test_new),
          {Former, x(Former), New, is_record(New) andalso x(New), Former =:= New}.
        """

        version_with = fn attributes ->
          compile_erlang("""
          -module(code_loading_test_new).
          -compile(nowarn_unused_record).
          #{attributes}
          """)
        end

        first = version_with.("-export_record([point]).\n-record #point{x = 1, y = 2}.")
        changed = version_with.("-export_record([point]).\n-record #point{x = 3}.")
        dropped = version_with.("")
        private = version_with.("-record #point{x = 1, y = 2}.")

        calls = for new <- [first, changed, dropped, private], do: {:runs, [first, new]}

        assert_loads_like_beam(source, calls, [first, changed, dropped, private], tmp_dir)
      end
    end

    test "raises an error that names the issue in an app, which can't compile BEAM files yet", %{
      tmp_dir: tmp_dir
    } do
      main =
        compile_erlang("""
        -module(code_loading_test_no_compiler).
        -export([load/2]).
        load(Module, Binary) -> erlang:load_module(Module, Binary).
        """)

      assert [{:crash, message}] =
               run_js(main, [load: [@new, version(1)]], tmp_dir, otp_module_opts([:erlang]))

      assert message =~ "not yet ported"
      assert message =~ "3297"
    end
  end
end
