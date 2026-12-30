defmodule Hologram.Compiler.Bytecode.CodeLoadingTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.SharedNames

  @moduletag :tmp_dir

  # Returns the :setup_js that defines erlang:load_module/2, which loads the given BEAM binary with all
  # its functions pausable, whatever binary it gets. Calls to the given MFAs can pause too.
  defp load_module_js(binary, outside_pausable_mfas, stacktraces?) do
    %BeamFile{module: module} = beam_file = BeamFile.read(binary)
    own_mfas = Enum.map(beam_file.functions, &{module, &1.name, &1.arity})

    {js, names} =
      beam_file
      |> Bytecode.compile(families(),
        drops_frames?: true,
        pausable_mfas: MapSet.new(own_mfas ++ outside_pausable_mfas),
        stacktraces?: stacktraces?
      )
      |> SharedNames.extract()

    """
    globalThis.Erlang["load_module/2"] = (module, _binary) => {
      ERTS.codeTable.loadModule(Type.atomToString(module), () => {
        #{SharedNames.declarations_js(names)}
        #{js}
      });

      return Type.tuple([Type.atom("module"), module]);
    };
    """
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
    #{load_module_js(loaded, [], true)}
    """

    opts = [
      other_modules: otp_opts[:other_modules],
      ported: [{:erlang, :load_module, 2} | otp_opts[:ported]],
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

    # Starts like a gzip file, but is too short for one.
    cut_gzip = binary_part(:zlib.gzip(main), 0, 19)

    garbage = ["garbage that isn't a BEAM file", cut_gzip]
    binaries = [main <> "abc" | files ++ truncated ++ garbage]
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
        for(data <- ["", ["ab", 1], :abc, [256] | garbage], do: {:gunzip, [data]}) ++
        for name <- [:Code, "Code", ~c"Cod", ~c"Codes", [67, 111, 100, 256], [67, 111, 100 | 101]],
            function <- [:chunk, :get_chunk],
            do: {function, [main, name]}

    assert_runs_like_beam(source, calls ++ error_calls, tmp_dir, other_modules: [code])

    # Client-only: the BEAM unpacks the file. code catches what gunzip/1 raises, but not this error.
    gzipped = :zlib.gzip(main)
    gzip_calls = [get_chunk: [gzipped, ~c"Code"], module_md5: [gzipped]]

    for result <- run_js(main, gzip_calls, tmp_dir, other_modules: [code]) do
      assert {:crash, message} = result
      assert message =~ "Function :zlib.gunzip/1 is not yet ported for gzip data."
    end
  end

  test "purging old code and checking processes for it run like on the BEAM", %{tmp_dir: tmp_dir} do
    loaded =
      compile_erlang("""
      -module(code_loading_test_purged).
      -export([
        calls/1, waits/1, tail_applies/1, tail_calls/1, tail_calls_fun/1,
        checks/1, purges/1, soft_purges/1, tail_checks/1, tail_purges/1, tail_soft_purges/1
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

    erlang_opts =
      [:erlang]
      |> otp_module_opts()
      |> Keyword.update!(:ported, &[{:erlang, :load_module, 2} | &1])

    for stacktraces? <- [true, false] do
      opts = [
        pausable: :all,
        setup_js: load_module_js(loaded, [{:code_loading_test_purge, :wait, 1}], stacktraces?),
        stacktraces: stacktraces?,
        stacktraces?: stacktraces?
      ]

      assert run_js(main, calls, tmp_dir, opts ++ erlang_opts) == beam_results
    end
  end
end
