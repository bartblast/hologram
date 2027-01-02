defmodule Hologram.Test.BytecodeRunnerTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.BytecodeRunner

  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.Bytecode.BeamFile
  alias Hologram.Compiler.Bytecode.Context
  alias Hologram.Compiler.Bytecode.Instructions
  alias Hologram.Compiler.Bytecode.UnsupportedError
  alias Hologram.Test.MadeFun

  @moduletag :tmp_dir

  # Test-only family: one made-up instruction per way a function can end.
  defmodule Ending do
    @moduledoc false

    @spec instructions() :: [atom | {atom, atom}]
    def instructions, do: [:clause_fail, :js_throw]

    @spec encode(BeamFile.instruction(), Context.t()) :: {iodata, Context.t()}
    def encode(instruction, context)

    def encode(:clause_fail, context), do: Context.jump(context, context.fail)

    def encode(:js_throw, context), do: {~s/throw new Error("compiled code broke");/, context}
  end

  @identity_source """
  -module(bytecode_runner_test_identity).
  -export([id/1]).
  id(X) -> X.
  """

  @loop_source """
  -module(bytecode_runner_test_loop).
  -export([loop/0]).
  loop() -> loop().
  """

  # The registered field names of Range as a binary.
  @range_fields_js ~s/Type.bitstring(ERTS.structFields["Range"].join(","))/

  defp ending_beam_file(instruction) do
    %BeamFile{
      module: :bytecode_runner_test_ending,
      exports: MapSet.new([{:f, 1}]),
      functions: [%{name: :f, arity: 1, entry: 2, fail: 1, location: nil, body: [instruction]}]
    }
  end

  defp os_process_alive?(os_pid) do
    case :os.type() do
      {:win32, _name} ->
        {output, 0} = System.cmd("tasklist", ["/FI", "PID eq #{os_pid}", "/NH"])
        output =~ ~r/\b#{os_pid}\b/

      _unix ->
        {_output, status} = System.cmd("kill", ["-0", os_pid], stderr_to_stdout: true)
        status == 0
    end
  end

  test "terms round-trip through a compiled identity function", %{tmp_dir: tmp_dir} do
    values = [
      0,
      -5,
      123_456_789_012_345_678_901_234_567_890,
      -123_456_789_012_345_678_901_234_567_890,
      1.5,
      0.0,
      -0.0,
      -1.0e300,
      :abc,
      :"it's \"quoted\"",
      "",
      "abc",
      "zażółć",
      <<255, 0, 128>>,
      <<1, 2, 3::5>>,
      <<1::1>>,
      [],
      [1, [2, :a], "b"],
      [1, 2 | 3],
      [1 | :tail],
      {},
      {1, {2, {3.0}}},
      %{},
      %{:a => 1, "b" => [2, %{c: {3}}], {4} => -0.0}
    ]

    assert_runs_like_beam(@identity_source, Enum.map(values, &{:id, [&1]}), tmp_dir)
  end

  test "a JS-built arg comes back as its inspect text", %{tmp_dir: tmp_dir} do
    binary = compile_erlang(@identity_source)
    pid_js = ~s/Type.pid("my_node@my_host", [11, 222, 0])/

    assert run_js(binary, [{:id, [{:js, pid_js}]}], tmp_dir) == [
             {:ok, {:js_term, :pid, "#PID<1.11.222>"}}
           ]
  end

  test "a JS-built fun comes back as its inspect text", %{tmp_dir: tmp_dir} do
    binary = compile_erlang(@identity_source)
    fun_js = ~s/Type.compiledFunction(Type.alias("MyModule"), null, 1, 0, 0, [], () => null)/

    assert [{:ok, {:js_term, :anonymous_function, text}}] =
             run_js(binary, [{:id, [{:js, fun_js}]}], tmp_dir)

    assert is_binary(text)
  end

  describe "a made-up fun arg" do
    @apply_source """
    -module(bytecode_runner_test_apply).
    -export([run/2, in_list/2, in_improper_list/2, in_tuple/2, in_map/2, nested/2]).
    run(F, Args) -> apply(F, Args).
    in_list([_, F], Args) -> apply(F, Args).
    in_improper_list([_ | F], Args) -> apply(F, Args).
    in_tuple({_, {F}}, Args) -> apply(F, Args).
    in_map(Map, Args) -> [F] = maps:keys(Map), [G] = maps:values(Map), {apply(F, Args), apply(G, Args)}.
    nested(F, Args) -> apply(apply(F, []), Args).
    """

    # Each outcome holds its own number, so a hash that differs on JS shows in the result.
    defp numbered_fun(arity) do
      outcomes = Enum.map(1..97, &{:value, &1})
      MadeFun.build(arity, List.to_tuple(outcomes))
    end

    test "picks the same outcome as on the BEAM for args of every type", %{tmp_dir: tmp_dir} do
      values = [
        0,
        1,
        -1,
        -5,
        999_983,
        -999_983,
        123_456_789_012_345_678_901_234_567_890,
        -123_456_789_012_345_678_901_234_567_890,
        0.0,
        -0.0,
        1.0,
        -2.5,
        1.0e300,
        :abc,
        :zażółć,
        nil,
        "",
        "abc",
        "zażółć",
        <<255, 0, 128>>,
        <<1::1>>,
        <<0::7>>,
        <<1, 2, 3::5>>,
        [],
        [1, [2, :a], "b"],
        [1, 2 | 3],
        [1 | :tail],
        {},
        {1, {2, {3.0}}},
        %{},
        %{:a => 1, "b" => [2], {4} => -0.0},
        &:erlang.abs/1
      ]

      calls = Enum.map(values, &{:run, [numbered_fun(1), [&1]]})

      assert_runs_like_beam(@apply_source, calls, tmp_dir)
    end

    test "runs like on the BEAM for each arity", %{tmp_dir: tmp_dir} do
      calls =
        for arity <- 0..MadeFun.max_arity(),
            fun <- [numbered_fun(arity), MadeFun.build(arity, {:args})] do
          {:run, [fun, Enum.take([:a, "b", 3], arity)]}
        end

      ordered = MadeFun.build(2, {:ordered})

      ordered_calls =
        Enum.map([[1, 2], [2, 1], [1, 1.0], [:a, "a"]], &{:run, [ordered, &1]})

      assert_runs_like_beam(@apply_source, calls ++ ordered_calls, tmp_dir)
    end

    test "raises like on the BEAM with each class", %{tmp_dir: tmp_dir} do
      calls =
        for class <- [:error, :throw, :exit],
            do: {:run, [MadeFun.build(2, {{:raise, class}}), [1, [:a]]]}

      assert run_beam(compile_erlang(@apply_source), calls) ==
               Enum.map([:error, :throw, :exit], &{:error, &1, {:made_fun, [1, [:a]]}})

      assert_runs_like_beam(@apply_source, calls, tmp_dir)
    end

    test "is encoded inside a list, tuple, map and another made-up fun", %{tmp_dir: tmp_dir} do
      fun = numbered_fun(1)
      echo = MadeFun.build(1, {:args})

      calls = [
        {:in_list, [[1, fun], ["x"]]},
        {:in_improper_list, [[1 | fun], ["x"]]},
        {:in_tuple, [{1, {fun}}, ["x"]]},
        {:in_map, [%{fun => echo}, ["x"]]},
        {:nested, [MadeFun.build(0, {{:value, fun}}), ["x"]]}
      ]

      assert_runs_like_beam(@apply_source, calls, tmp_dir)
    end

    test "runs whatever families the module is compiled with", %{tmp_dir: tmp_dir} do
      fun = numbered_fun(1)

      assert [{:ok, {:js_term, :anonymous_function, _text}}] =
               run_js(compile_erlang(@identity_source), [{:id, [fun]}], tmp_dir,
                 families: [Instructions.Calls]
               )
    end

    test "raises when it's another local fun", %{tmp_dir: tmp_dir} do
      binary = compile_erlang(@identity_source)
      fun = fn x -> x end

      for arg <- [fun, [MadeFun.build(1, {:args}), fun], MadeFun.build(1, {{:value, fun}})] do
        assert_raise UnsupportedError,
                     ~r/can't encode #Function<.*> as a bytecode constant/,
                     fn ->
                       run_js(binary, [{:id, [arg]}], tmp_dir)
                     end
      end
    end
  end

  # Node resolves the script's real path, so imports relative to the symlinked path would break.
  # Skipped where no symlink can be made (Windows without the privilege).
  test "runs in a tmp dir reached through a symlink", %{tmp_dir: tmp_dir} do
    real_dir = Path.join(tmp_dir, "a/b/c")
    link_dir = Path.join(tmp_dir, "link")
    File.mkdir_p!(real_dir)

    if File.ln_s(real_dir, link_dir) == :ok do
      assert run_js(compile_erlang(@identity_source), [{:id, [:a]}], link_dir) == [{:ok, :a}]
    end
  end

  # Loading jsdom would make every run of compiled code several times slower. An import of jsdom
  # alone defines no document, so the loaded modules are checked too.
  test "runs without jsdom", %{tmp_dir: tmp_dir} do
    setup_js = """
    import {createRequire} from "node:module";

    const loadedPaths = Object.keys(createRequire(import.meta.url).cache);
    const isJsdomLoaded = loadedPaths.some((path) => /[\\\\/]jsdom[\\\\/]/.test(path));
    """

    result_js = "Type.tuple([Type.bitstring(typeof document), Type.boolean(isJsdomLoaded)])"

    assert run_js(compile_erlang(@identity_source), [{:id, [{:js, result_js}]}], tmp_dir,
             setup_js: setup_js
           ) == [{:ok, {"undefined", false}}]
  end

  test "setup JS runs after the module's JS and before the calls", %{tmp_dir: tmp_dir} do
    setup_js = """
    Interpreter.defineErlangFunction("bytecode_runner_test_identity", "id", 1, (x0) => Type.atom("replaced"));
    """

    assert run_js(compile_erlang(@identity_source), [{:id, [:a]}], tmp_dir, setup_js: setup_js) ==
             [{:ok, :replaced}]
  end

  test ":stacktraces is set before the module's JS, and off by default", %{tmp_dir: tmp_dir} do
    # A pausable function reads it when it's defined, and its entry block is its code, p, only when
    # it's off.
    setup_js = """
    const entryName = Erlang_Bytecode_Runner_Test_Identity["id/1"].entry.name;
    Interpreter.defineErlangFunction("bytecode_runner_test_identity", "entry_name", 0, () => Type.atom(entryName));
    """

    beam = compile_erlang(@identity_source)
    opts = [setup_js: setup_js, pausable: [{:bytecode_runner_test_identity, :id, 1}]]

    assert run_js(beam, [{:entry_name, []}], tmp_dir, opts) == [{:ok, :p}]

    assert run_js(beam, [{:entry_name, []}], tmp_dir, [{:stacktraces, true} | opts]) ==
             [{:ok, :""}]
  end

  test "the JS runtime has the BEAM's PCRE2 version", %{tmp_dir: tmp_dir} do
    source = """
    -module(bytecode_runner_test_pcre2_version).
    -export([run/1, version/0]).
    run(Pattern) -> re:run(<<"a">>, Pattern).
    version() -> re:version().
    """

    [version | _date] = String.split(:re.version())
    [major, minor] = String.split(version, ".")
    next_version = "#{major}.#{String.to_integer(minor) + 1}"

    calls =
      for condition <- ["=#{version}", ">=#{version}", ">=#{next_version}"] do
        {:run, ["(?(VERSION#{condition})a|b)"]}
      end

    assert_runs_like_beam(source, [{:version, []} | calls], tmp_dir)
  end

  test "the JS runtime has the server's answers about Unicode characters", %{tmp_dir: tmp_dir} do
    source = """
    -module(bytecode_runner_test_unicode_literals).
    -export([tokenize/1]).
    tokenize(Text) -> 'Elixir.String.Tokenizer':tokenize(Text).
    """

    setup_js = """
    const port = await import("#{import_url("assets/js/elixir/string/tokenizer.mjs")}");
    Interpreter.defineManuallyPortedFunction("String.Tokenizer", "tokenize/1", "public", port["tokenize/1"]);
    """

    calls = [{:tokenize, [~c"żółw"]}, {:tokenize, [~c"Ωa b"]}, {:tokenize, [~c"a€"]}]

    assert_runs_like_beam(source, calls, tmp_dir, setup_js: setup_js)
  end

  test "registers the atoms that only function bodies name", %{tmp_dir: tmp_dir} do
    source = """
    -module(bytecode_runner_test_body_atoms).
    -export([f/1]).
    f(only_matched_1) -> 1;
    f(only_matched_2) -> 2;
    f(3) -> only_called_1:f(3);
    f(_) -> 3.
    """

    other_source = """
    -module(bytecode_runner_test_other_body_atoms).
    -export([g/1]).
    g(only_matched_3) -> 1;
    g(only_matched_4) -> 2;
    g(3) -> only_called_2:g(3);
    g(_) -> 3.
    """

    setup_js = """
    Interpreter.defineErlangFunction("bytecode_runner_test_setup", "h", 1, () => Type.atom("in_setup"));
    """

    assert run_js(compile_erlang(source), [{:f, [1]}], tmp_dir,
             other_modules: [compile_erlang(other_source)],
             setup_js: setup_js
           ) == [{:ok, 3}]

    script =
      tmp_dir
      |> Path.join("run.mjs")
      |> File.read!()

    assert script =~
             ~s/{\nType.registerAtoms(["only_called_1", "only_matched_1", "only_matched_2", / <>
               ~s/"only_called_2", "only_matched_3", "only_matched_4"]);\n/

    # Heredocs, like the script's own, have the line endings of their source file, which Git can make
    # CRLF on Windows.
    assert script =~ """
           Type.registerAtoms(["in_setup"]);
           #{setup_js}
           """
  end

  test "a timeout that isn't 1 to 4294967295 milliseconds raises before node starts", %{
    tmp_dir: tmp_dir
  } do
    for timeout <- [:infinity, 0, 4_294_967_296] do
      assert_raise ArgumentError, ~r/:timeout must be .*, got: #{inspect(timeout)}$/, fn ->
        run_js(compile_erlang(@identity_source), [{:id, [:a]}], tmp_dir, timeout: timeout)
      end
    end

    script_path = Path.join(tmp_dir, "run.mjs")
    refute File.exists?(script_path)
  end

  test "a node run past the timeout is killed and raises naming the module", %{tmp_dir: tmp_dir} do
    # Written synchronously, since the loop blocks node's event loop before a buffered write. On a
    # slow machine node may be killed before it prints it.
    setup_js = """
    import {writeSync} from "node:fs";
    writeSync(1, `node pid ${process.pid}\\n`);
    """

    error =
      assert_raise RuntimeError,
                   ~r/didn't finish running :bytecode_runner_test_loop in 3000 ms/,
                   fn ->
                     run_js(compile_erlang(@loop_source), [{:loop, []}], tmp_dir,
                       setup_js: setup_js,
                       timeout: 3000
                     )
                   end

    [_match, os_pid] = Regex.run(~r/^node \(OS process (\d+)\)/, error.message)
    refute os_process_alive?(os_pid)

    case Regex.run(~r/^node pid (\d+)$/m, error.message) do
      [_match, printed_os_pid] -> assert printed_os_pid == os_pid
      nil -> :ok
    end
  end

  test "a node run past the timeout is killed even when it hasn't printed anything", %{
    tmp_dir: tmp_dir
  } do
    error =
      assert_raise RuntimeError,
                   ~r/didn't finish running :bytecode_runner_test_loop in 1 ms/,
                   fn ->
                     run_js(compile_erlang(@loop_source), [{:loop, []}], tmp_dir, timeout: 1)
                   end

    [_match, os_pid] = Regex.run(~r/^node \(OS process (\d+)\)/, error.message)
    refute os_process_alive?(os_pid)
  end

  # The lines are written synchronously, so the exit can't lose them, and the exit comes before the
  # runner's own result lines.
  test "a failed node run raises with its output without the result lines", %{tmp_dir: tmp_dir} do
    setup_js = """
    import {writeSync} from "node:fs";
    writeSync(1, "first warning\\nBYTECODE_RUNNER_RESULT 1\\nsecond warning\\nBYTECODE_RUNNER_RESULT 2\\nlast error\\n");
    process.exit(3);
    """

    error =
      assert_raise RuntimeError, fn ->
        run_js(compile_erlang(@identity_source), [{:id, [:a]}], tmp_dir, setup_js: setup_js)
      end

    assert error.message ==
             "node failed with exit status 3. Output without its 2 result lines:\n" <>
               "first warning\nsecond warning\nlast error\n"
  end

  test "a node run with a wrong number of results raises with its output without the result lines",
       %{tmp_dir: tmp_dir} do
    setup_js = """
    import {writeSync} from "node:fs";
    writeSync(1, "first warning\\nBYTECODE_RUNNER_RESULT 1\\nbroken BYTECODE_RUNNER_RESULT 2\\n");
    process.exit(0);
    """

    calls = [{:id, [:a]}, {:id, [:b]}]

    error =
      assert_raise RuntimeError, fn ->
        run_js(compile_erlang(@identity_source), calls, tmp_dir, setup_js: setup_js)
      end

    assert error.message ==
             "expected 2 results from node, got 1. Output without its 1 result lines:\n" <>
               "first warning\nbroken BYTECODE_RUNNER_RESULT 2\n"
  end

  test "run_beam/3 gives values and caught errors" do
    binary = compile_erlang(@identity_source)

    assert run_beam(binary, [{:id, [:a]}, {:id, []}]) == [
             {:ok, :a},
             {:error, :error, :undef}
           ]
  end

  test "run_beam/3 raises for a timeout that isn't 1 to 4294967295 milliseconds" do
    for timeout <- [:infinity, 0, 4_294_967_296] do
      assert_raise ArgumentError, ~r/:timeout must be .*, got: #{inspect(timeout)}$/, fn ->
        run_beam(compile_erlang(@identity_source), [{:id, [:a]}], timeout: timeout)
      end
    end
  end

  test "run_beam/3 runs each call with an empty mailbox" do
    binary =
      compile_erlang("""
      -module(bytecode_runner_test_mailbox).
      -export([leave/0, take/0]).
      leave() -> self() ! left.
      take() -> receive M -> M after 0 -> empty end.
      """)

    send(self(), :from_test)

    assert run_beam(binary, [{:leave, []}, {:take, []}]) == [{:ok, :left}, {:ok, :empty}]
    assert_received :from_test
    refute_received _message
  end

  test "run_beam/3 raises naming a call that blocks past the timeout" do
    binary =
      compile_erlang("""
      -module(bytecode_runner_test_block).
      -export([block/1]).
      block(X) -> receive X -> X end.
      """)

    assert_raise RuntimeError,
                 ":bytecode_runner_test_block.block(:a) didn't finish on the BEAM in 50 ms",
                 fn -> run_beam(binary, [{:block, [:a]}], timeout: 50) end

    refute_receive _message
  end

  test "run_beam/3 raises naming a call that's killed" do
    binary =
      compile_erlang("""
      -module(bytecode_runner_test_kill).
      -export([f/1]).
      f(_X) -> exit(self(), kill), receive after infinity -> ok end.
      """)

    assert_raise RuntimeError,
                 ":bytecode_runner_test_kill.f(:a) was killed on the BEAM",
                 fn -> run_beam(binary, [{:f, [:a]}]) end

    refute_receive _message
  end

  test "run_beam/3 gives an exit signal as an exit error" do
    binary =
      compile_erlang("""
      -module(bytecode_runner_test_exit_signal).
      -export([f/0]).
      f() -> exit(self(), stop), receive after infinity -> ok end.
      """)

    assert run_beam(binary, [{:f, []}]) == [{:error, :exit, :stop}]
    assert run_beam_with_stacktrace(binary, [{:f, []}]) == [{:error, :exit, :stop, []}]
  end

  test "erlang:self/0 runs on the JS side", %{tmp_dir: tmp_dir} do
    binary =
      compile_erlang("""
      -module(bytecode_runner_test_self).
      -export([f/0]).
      f() -> self().
      """)

    assert run_js(binary, [{:f, []}], tmp_dir) == [{:ok, {:js_term, :pid, "#PID<0.0.0>"}}]
  end

  test "run_js/4 runs each call with an empty process dictionary", %{tmp_dir: tmp_dir} do
    binary =
      compile_erlang("""
      -module(bytecode_runner_test_process_dictionary).
      -export([leave/0, take/0]).
      leave() -> put(key, left).
      take() -> get(key).
      """)

    assert run_js(binary, [{:leave, []}, {:take, []}], tmp_dir) ==
             [{:ok, :undefined}, {:ok, :undefined}]
  end

  test "a timer the last call leaves pending doesn't keep node running", %{tmp_dir: tmp_dir} do
    binary =
      compile_erlang("""
      -module(bytecode_runner_test_pending_timer).
      -export([f/0]).
      f() -> erlang:send_after(60000, self(), msg), ok.
      """)

    assert run_js(binary, [{:f, []}], tmp_dir) == [{:ok, :ok}]
  end

  test "other modules are loaded on both sides", %{tmp_dir: tmp_dir} do
    other_binary =
      compile_erlang("""
      -module(bytecode_runner_test_other).
      -export([f/1]).
      f(X) -> {other, X}.
      """)

    source = """
    -module(bytecode_runner_test_calls_other).
    -export([g/1]).
    g(X) -> bytecode_runner_test_other:f(X).
    """

    assert_runs_like_beam(source, [{:g, [:a]}, {:g, [[1, 2]]}], tmp_dir,
      other_modules: [other_binary]
    )
  end

  describe "other modules kept from an earlier run" do
    setup do
      other_binary =
        compile_erlang("""
        -module(bytecode_runner_test_kept).
        -export([a/0, b/0]).
        a() -> {kept, self()}.
        b() -> bytecode_runner_test_kept_absent:c(kept).
        """)

      binary =
        compile_erlang("""
        -module(bytecode_runner_test_calls_kept).
        -export([f/0, g/0]).
        f() -> {bytecode_runner_test_kept:a()}.
        g() -> {bytecode_runner_test_kept:b()}.
        """)

      [
        binary: binary,
        other_binary: other_binary,
        root: {:js_term, :pid, "#PID<0.0.0>"},
        spawned: {:js_term, :pid, "#PID<0.3.0>"}
      ]
    end

    test "give the results and the script of the first run", %{
      binary: binary,
      other_binary: other_binary,
      spawned: spawned,
      tmp_dir: tmp_dir
    } do
      {Range, range_binary, _file} = :code.get_object_code(Range)
      opts = [other_modules: [other_binary, range_binary], pausable: :all]
      script_path = Path.join(tmp_dir, "run.mjs")

      results = run_js(binary, [f: [], g: []], tmp_dir, opts)
      script = File.read!(script_path)
      File.rm!(script_path)

      assert [{:ok, {{:kept, ^spawned}}}, {:error, :error, _undef}] = results
      assert run_js(binary, [f: [], g: []], tmp_dir, opts) == results
      assert File.read!(script_path) == script
    end

    test "aren't compiled again", %{tmp_dir: tmp_dir} do
      # The MD5 is a new one each time, so nothing is kept for the module before the first run.
      other_beam_file = %{ending_beam_file(:clause_fail) | md5: :crypto.strong_rand_bytes(16)}

      binary =
        compile_erlang("""
        -module(bytecode_runner_test_calls_ending).
        -export([f/0]).
        f() -> {bytecode_runner_test_ending:f(7)}.
        """)

      opts = [families: [Ending | Bytecode.families()], other_modules: [other_beam_file]]

      # Only the other module has an instruction of this family, and no test running at the same time
      # uses the family.
      count_compiles = fn ->
        count_calls({Ending, :encode, 2}, fn ->
          assert run_js(binary, [f: []], tmp_dir, opts) == [{:error, :error, :function_clause}]
        end)
      end

      assert count_compiles.() == 1
      assert count_compiles.() == 0
    end

    test "have the same key when the pausable sets differ only in functions the module doesn't name",
         %{
           binary: binary,
           other_binary: other_binary,
           tmp_dir: tmp_dir
         } do
      kept_keys = fn ->
        for {key, _value} <- :persistent_term.get(),
            is_tuple(key),
            :bytecode_runner_test_kept in Tuple.to_list(key),
            into: MapSet.new(),
            do: key
      end

      callee = {:bytecode_runner_test_kept, :a, 0}

      # No other test may run with this function and the callee alone, since what it kept would stay.
      caller = {:bytecode_runner_test_calls_kept, :g, 0}

      opts = [other_modules: [other_binary]]

      run_js(binary, [f: []], tmp_dir, [{:pausable, [callee]} | opts])
      keys = kept_keys.()
      run_js(binary, [f: []], tmp_dir, [{:pausable, [caller, callee]} | opts])

      assert MapSet.size(keys) > 0
      assert kept_keys.() == keys
    end

    test "aren't used for the module cut down to other functions", %{
      binary: binary,
      other_binary: other_binary,
      root: root,
      tmp_dir: tmp_dir
    } do
      beam_file = BeamFile.read(other_binary)

      cut_beam_file = %{
        beam_file
        | exports: MapSet.new(b: 0),
          functions: Enum.filter(beam_file.functions, &(&1.name == :b))
      }

      assert cut_beam_file.md5 == beam_file.md5

      assert run_js(binary, [f: []], tmp_dir, other_modules: [beam_file]) ==
               [ok: {{:kept, root}}]

      assert run_js(binary, [f: []], tmp_dir, other_modules: [cut_beam_file]) ==
               [{:error, :error, :undef}]
    end

    test "aren't used with another pausable set", %{
      binary: binary,
      other_binary: other_binary,
      tmp_dir: tmp_dir
    } do
      caller = {:bytecode_runner_test_calls_kept, :f, 0}
      callee = {:bytecode_runner_test_kept, :a, 0}

      scripts =
        for pausable <- [[caller], [caller, callee], [caller]] do
          run_js(binary, [f: []], tmp_dir, other_modules: [other_binary], pausable: pausable)

          tmp_dir
          |> Path.join("run.mjs")
          |> File.read!()
        end

      define_pausable = ~s/definePausableFunction(m, "a", 0/

      assert Enum.map(scripts, &(&1 =~ define_pausable)) == [false, true, false]
    end
  end

  test "otp_module_opts/1 gives compiled modules and their hand ports" do
    opts = otp_module_opts([:io, :lists])

    assert Enum.map(opts[:other_modules], &:beam_lib.info(&1)[:module]) == [:io, :lists]
    assert {:lists, :keyfind, 3} in opts[:ported]
  end

  describe "the :ported option" do
    # The setup JS defines a function's port only when the compiled JS lacks the function, so a run
    # gives the port's result only for a function left out of it.
    setup do
      binary =
        compile_erlang("""
        -module(bytecode_runner_test_ported).
        -export([caller/1, f/1, g/1]).
        caller(X) -> {f(X), g(X)}.
        f(X) -> {compiled_f, X}.
        g(X) -> {compiled_g, X}.
        """)

      setup_js = """
      for (const name of ["f", "g"]) {
        if (!(`${name}/1` in Erlang_Bytecode_Runner_Test_Ported)) {
          Interpreter.defineErlangFunction("bytecode_runner_test_ported", name, 1, (x) =>
            Type.tuple([Type.atom("ported"), x]),
          );
        }
      }
      """

      [binary: binary, setup_js: setup_js]
    end

    test "runs the ports of the main module's functions, also when compiled code calls them", %{
      binary: binary,
      setup_js: setup_js,
      tmp_dir: tmp_dir
    } do
      calls = [{:f, [1]}, {:g, [1]}, {:caller, [1]}]
      ported = [{:bytecode_runner_test_ported, :f, 1}, {:bytecode_runner_test_other, :g, 1}]

      expected = [
        {:ok, {:ported, 1}},
        {:ok, {:compiled_g, 1}},
        {:ok, {{:ported, 1}, {:compiled_g, 1}}}
      ]

      for pausable <- [:listed, :all] do
        assert run_js(binary, calls, tmp_dir,
                 pausable: pausable,
                 ported: ported,
                 setup_js: setup_js
               ) == expected
      end
    end

    test "goes together with :skip", %{binary: binary, setup_js: setup_js, tmp_dir: tmp_dir} do
      assert run_js(binary, [{:caller, [1]}], tmp_dir,
               ported: [{:bytecode_runner_test_ported, :f, 1}],
               setup_js: setup_js,
               skip: MapSet.new(g: 1)
             ) == [{:ok, {{:ported, 1}, {:ported, 1}}}]
    end

    test "runs the ports of the other modules' functions", %{
      binary: other_binary,
      setup_js: setup_js,
      tmp_dir: tmp_dir
    } do
      source = """
      -module(bytecode_runner_test_ported_caller).
      -export([f/1]).
      f(X) -> {bytecode_runner_test_ported:f(X), bytecode_runner_test_ported:g(X)}.
      """

      assert run_js(compile_erlang(source), [{:f, [1]}], tmp_dir,
               other_modules: [other_binary],
               ported: [{:bytecode_runner_test_ported, :f, 1}],
               setup_js: setup_js
             ) == [{:ok, {{:ported, 1}, {:compiled_g, 1}}}]
    end
  end

  test "the field names of the other modules' struct types are registered", %{tmp_dir: tmp_dir} do
    {Range, range_binary, _file} = :code.get_object_code(Range)
    binary = compile_erlang(@identity_source)
    calls = [{:id, [{:js, @range_fields_js}]}]

    assert run_js(binary, calls, tmp_dir, other_modules: [range_binary]) ==
             [{:ok, "first,last,step"}]
  end

  test "the field names of the main module's struct type are registered", %{tmp_dir: tmp_dir} do
    {:module, module, binary, _result} =
      defmodule MainStruct do
        @moduledoc false

        defstruct [:b, :a]

        @spec id(term) :: term
        def id(term), do: term
      end

    fields_js = ~s/Type.bitstring(ERTS.structFields["#{inspect(module)}"].join(","))/

    assert run_js(binary, [{:id, [{:js, fields_js}]}], tmp_dir) == [{:ok, "b,a"}]
  end

  test "the field names of struct types are looked up by the type", %{tmp_dir: tmp_dir} do
    # A type with no Elixir prefix has a prefixed namesake with other fields.
    binaries =
      for {name, fields} <- [
            {:bytecode_runner_test_struct, [:b, :a]},
            {:"Elixir.bytecode_runner_test_struct", [:d, :c]},
            {:"Elixir.:bytecode_runner_test_struct", [:f, :e]}
          ] do
        {:module, _module, binary, _result} =
          Module.create(name, quote(do: defstruct(unquote(fields))), Macro.Env.location(__ENV__))

        binary
      end

    names_js = fn type_js -> "Type.bitstring(ERTS.structFieldNames(#{type_js}).join(\",\"))" end

    calls = [
      {:id, [{:js, names_js.(~s/Type.atom("bytecode_runner_test_struct")/)}]},
      {:id, [{:js, names_js.(~s/Type.alias("bytecode_runner_test_struct")/)}]},
      {:id, [{:js, names_js.(~s/Type.alias(":bytecode_runner_test_struct")/)}]}
    ]

    assert run_js(compile_erlang(@identity_source), calls, tmp_dir, other_modules: binaries) ==
             [{:ok, "b,a"}, {:ok, "d,c"}, {:ok, "f,e"}]
  end

  describe "the :prepared_other_modules option" do
    setup do
      other_binary =
        compile_erlang("""
        -module(bytecode_runner_test_prepared).
        -export([f/1, g/1]).
        f(X) -> {prepared, [X]}.
        g(X) -> bytecode_runner_test_prepared_absent:h(X).
        """)

      binary =
        compile_erlang("""
        -module(bytecode_runner_test_calls_prepared).
        -export([f/1, g/1]).
        f(X) -> {bytecode_runner_test_prepared:f(X)}.
        g(X) -> {bytecode_runner_test_prepared:g(X)}.
        """)

      prepared = prepare_other_modules([BeamFile.read(other_binary)], main: binary)

      [binary: binary, other_binary: other_binary, prepared: prepared]
    end

    test "gives the results and the script of :other_modules", %{
      binary: binary,
      other_binary: other_binary,
      prepared: prepared,
      tmp_dir: tmp_dir
    } do
      calls = [{:f, [1]}, {:g, [1]}, {:f, [MadeFun.build(1, {{:value, 1}})]}]
      script_path = Path.join(tmp_dir, "run.mjs")

      expected = run_js(binary, calls, tmp_dir, other_modules: [other_binary])
      expected_script = File.read!(script_path)
      File.rm!(script_path)

      assert [{:ok, {{:prepared, [1]}}}, {:error, :error, _undef}, {:ok, _fun}] = expected
      assert run_js(binary, calls, tmp_dir, prepared_other_modules: prepared) == expected
      assert File.read!(script_path) == expected_script
    end

    test "gives the results and the script of :other_modules with :ported", %{
      other_binary: other_binary,
      tmp_dir: tmp_dir
    } do
      binary =
        compile_erlang("""
        -module(bytecode_runner_test_ported_prepared).
        -export([f/1, g/1]).
        f(X) -> {compiled_f, X}.
        g(X) -> {f(X), bytecode_runner_test_prepared:f(X)}.
        """)

      ported = [
        {:bytecode_runner_test_ported_prepared, :f, 1},
        {:bytecode_runner_test_prepared, :f, 1}
      ]

      setup_js = """
      const modules = {
        main: ["bytecode_runner_test_ported_prepared", Erlang_Bytecode_Runner_Test_Ported_Prepared],
        other: ["bytecode_runner_test_prepared", Erlang_Bytecode_Runner_Test_Prepared],
      };

      for (const [tag, [name, proxy]] of Object.entries(modules)) {
        if (!("f/1" in proxy)) {
          Interpreter.defineErlangFunction(name, "f", 1, (x) =>
            Type.tuple([Type.atom(tag), x]),
          );
        }
      }
      """

      calls = [{:f, [1]}, {:g, [1]}]
      script_path = Path.join(tmp_dir, "run.mjs")

      expected = [{:ok, {:main, 1}}, {:ok, {{:main, 1}, {:other, 1}}}]

      assert run_js(binary, calls, tmp_dir,
               other_modules: [other_binary],
               ported: ported,
               setup_js: setup_js
             ) == expected

      expected_script = File.read!(script_path)
      File.rm!(script_path)

      prepared =
        prepare_other_modules([BeamFile.read(other_binary)], main: binary, ported: ported)

      assert run_js(binary, calls, tmp_dir,
               prepared_other_modules: prepared,
               setup_js: setup_js
             ) == expected

      assert File.read!(script_path) == expected_script
    end

    test "registers the field names of the struct types", %{tmp_dir: tmp_dir} do
      {Range, range_binary, _file} = :code.get_object_code(Range)
      binary = compile_erlang(@identity_source)
      prepared = prepare_other_modules([BeamFile.read(range_binary)], main: binary)
      calls = [{:id, [{:js, @range_fields_js}]}]

      assert run_js(binary, calls, tmp_dir, prepared_other_modules: prepared) ==
               [{:ok, "first,last,step"}]
    end

    test "leaves the ported functions out of the modules", %{
      binary: binary,
      other_binary: other_binary,
      tmp_dir: tmp_dir
    } do
      ported = [{:bytecode_runner_test_prepared, :f, 1}, {:another_module, :g, 1}]

      prepared =
        prepare_other_modules([BeamFile.read(other_binary)], main: binary, ported: ported)

      calls = [{:f, [1]}, {:g, [1]}]

      assert [js] = prepared.js
      refute js =~ ~s'(m, "f", 1,'
      assert js =~ ~s'(m, "g", 1,'

      assert run_js(binary, calls, tmp_dir, prepared_other_modules: prepared) ==
               run_js(binary, calls, tmp_dir, other_modules: [other_binary], ported: ported)
    end

    test "raises together with an option it can't take", %{
      binary: binary,
      other_binary: other_binary,
      prepared: prepared,
      tmp_dir: tmp_dir
    } do
      for {name, value} <- [
            other_modules: [other_binary],
            pausable: :all,
            ported: [{:bytecode_runner_test_prepared, :f, 1}],
            stacktraces?: false
          ] do
        assert_raise ArgumentError,
                     ":prepared_other_modules can't be given together with #{inspect(name)}",
                     fn ->
                       run_js(binary, [{:f, [1]}], tmp_dir, [
                         {:prepared_other_modules, prepared},
                         {name, value}
                       ])
                     end
      end
    end
  end

  describe "the :prepared_other_modules option with pausable modules" do
    # Each function gives the process it runs in: JS runs a plain function as the root process, and a
    # pausable one runs as a process of its own. The first module names an atom only in a function
    # body, as a case of a switch, and the second one makes it on load, in a literal.
    setup do
      first_binary =
        compile_erlang("""
        -module(bytecode_runner_test_pausable_first).
        -export([f/1, g/1]).
        f(X) -> {self(), kind(X), bytecode_runner_test_pausable_second:f(X)}.
        kind(bytecode_runner_test_shared_atom) -> 1;
        kind(bytecode_runner_test_other_atom) -> 2;
        kind(_X) -> 3.
        g(Fun) -> {self(), Fun(1)}.
        """)

      second_binary =
        compile_erlang("""
        -module(bytecode_runner_test_pausable_second).
        -export([f/1]).
        f(X) -> {self(), X, {bytecode_runner_test_shared_atom, [1]}}.
        """)

      binary =
        compile_erlang("""
        -module(bytecode_runner_test_calls_pausable).
        -export([f/1, g/1, h/0]).
        f(X) -> {self(), bytecode_runner_test_pausable_first:f(X)}.
        g(Fun) -> {bytecode_runner_test_pausable_first:g(Fun)}.
        h() -> self().
        """)

      naming_binary =
        compile_erlang("""
        -module(bytecode_runner_test_names_main).
        -export([f/0]).
        f() -> {bytecode_runner_test_calls_pausable:h()}.
        """)

      [
        beam_files: Enum.map([first_binary, second_binary], &BeamFile.read/1),
        binary: binary,
        naming_beam_file: BeamFile.read(naming_binary),
        root: {:js_term, :pid, "#PID<0.0.0>"},
        spawned: {:js_term, :pid, "#PID<0.3.0>"}
      ]
    end

    defp run_with_script(binary, calls, tmp_dir, opts) do
      script_path = Path.join(tmp_dir, "run.mjs")
      results = run_js(binary, calls, tmp_dir, opts)
      script = File.read!(script_path)
      File.rm!(script_path)

      {results, script}
    end

    test "gives the results and the script of :other_modules", %{
      beam_files: beam_files,
      binary: binary,
      root: root,
      spawned: spawned,
      tmp_dir: tmp_dir
    } do
      calls = [f: [:bytecode_runner_test_shared_atom], g: [MadeFun.build(1, {{:value, 7}})]]

      list = [
        {:bytecode_runner_test_calls_pausable, :f, 1},
        {:bytecode_runner_test_pausable_first, :f, 1}
      ]

      for {pausable, main_opts, pid} <- [
            {:listed, [main: binary], root},
            {:all, [], spawned},
            {:all, [main: binary], spawned},
            {list, [], spawned},
            {list, [main: binary], spawned}
          ] do
        {results, script} =
          run_with_script(binary, calls, tmp_dir, other_modules: beam_files, pausable: pausable)

        assert [{:ok, {^pid, {^pid, 1, {^pid, _atom, _literal}}}}, {:ok, _g}] = results

        prepared = prepare_other_modules(beam_files, [{:pausable, pausable} | main_opts])

        assert "bytecode_runner_test_shared_atom" in prepared.body_atoms

        assert run_with_script(binary, calls, tmp_dir, prepared_other_modules: prepared) ==
                 {results, script}
      end
    end

    test "raises when a prepared module names a pausable function it was prepared without", %{
      binary: binary,
      naming_beam_file: naming_beam_file,
      tmp_dir: tmp_dir
    } do
      prepared = prepare_other_modules([naming_beam_file], pausable: :all)

      assert_raise ArgumentError,
                   "the prepared modules were compiled without knowing that these functions they " <>
                     "name are pausable: :bytecode_runner_test_calls_pausable.h/0",
                   fn -> run_js(binary, [h: []], tmp_dir, prepared_other_modules: prepared) end
    end

    test "takes a prepared module that names a pausable function of the list it was prepared with",
         %{
           naming_beam_file: naming_beam_file,
           spawned: spawned,
           tmp_dir: tmp_dir
         } do
      binary =
        compile_erlang("""
        -module(bytecode_runner_test_calls_pausable).
        -export([f/0, h/0]).
        f() -> {bytecode_runner_test_names_main:f()}.
        h() -> self().
        """)

      pausable = [
        {:bytecode_runner_test_calls_pausable, :f, 0},
        {:bytecode_runner_test_calls_pausable, :h, 0},
        {:bytecode_runner_test_names_main, :f, 0}
      ]

      prepared = prepare_other_modules([naming_beam_file], pausable: pausable)

      {results, script} =
        run_with_script(binary, [f: []], tmp_dir,
          other_modules: [naming_beam_file],
          pausable: pausable
        )

      assert results == [{:ok, {{spawned}}}]

      assert run_with_script(binary, [f: []], tmp_dir, prepared_other_modules: prepared) ==
               {results, script}
    end

    test "raises together with :pausable", %{
      beam_files: beam_files,
      binary: binary,
      tmp_dir: tmp_dir
    } do
      prepared = prepare_other_modules(beam_files, pausable: :all)

      assert_raise ArgumentError,
                   ":prepared_other_modules can't be given together with :pausable",
                   fn ->
                     run_js(binary, [h: []], tmp_dir,
                       pausable: :all,
                       prepared_other_modules: prepared
                     )
                   end
    end

    test "can't be prepared with :listed, the default, without :main", %{beam_files: beam_files} do
      for opts <- [[], [pausable: :listed]] do
        assert_raise ArgumentError,
                     ~r/^modules can't be prepared with pausable: :listed without :main/,
                     fn -> prepare_other_modules(beam_files, opts) end
      end
    end

    test "a prepared module pauses in a function of the main module that can pause", %{
      naming_beam_file: naming_beam_file,
      tmp_dir: tmp_dir
    } do
      binary =
        compile_erlang("""
        -module(bytecode_runner_test_calls_pausable).
        -export([f/0, h/0]).
        f() -> {bytecode_runner_test_names_main:f()}.
        h() -> receive after 5 -> waited end.
        """)

      prepared = prepare_other_modules([naming_beam_file], main: binary)

      {results, script} =
        run_with_script(binary, [f: []], tmp_dir, other_modules: [naming_beam_file])

      assert results == [{:ok, {{:waited}}}]

      assert run_with_script(binary, [f: []], tmp_dir, prepared_other_modules: prepared) ==
               {results, script}
    end

    test "raises in a run with another main module than the one they were prepared for", %{
      beam_files: beam_files,
      binary: binary,
      tmp_dir: tmp_dir
    } do
      prepared = prepare_other_modules(beam_files, main: binary)

      same_name_binary =
        compile_erlang("""
        -module(bytecode_runner_test_calls_pausable).
        -export([h/0]).
        h() -> {self()}.
        """)

      for other_binary <- [same_name_binary, compile_erlang(@identity_source)] do
        assert_raise ArgumentError,
                     ~r/^the modules were prepared for another main module than/,
                     fn ->
                       run_js(other_binary, [h: []], tmp_dir, prepared_other_modules: prepared)
                     end
      end
    end

    test "raises in a run that skips other functions of the main module", %{
      beam_files: beam_files,
      binary: binary,
      tmp_dir: tmp_dir
    } do
      prepared = prepare_other_modules(beam_files, main: binary, skip: MapSet.new(g: 1))

      assert_raise ArgumentError,
                   "the modules were prepared for a main module with other skipped functions: " <>
                     "[g: 1], and not []",
                   fn -> run_js(binary, [h: []], tmp_dir, prepared_other_modules: prepared) end

      assert [{:ok, _pid}] =
               run_js(binary, [h: []], tmp_dir,
                 prepared_other_modules: prepared,
                 skip: MapSet.new(g: 1)
               )
    end

    test "takes :all with no modules", %{binary: binary, spawned: spawned, tmp_dir: tmp_dir} do
      prepared = prepare_other_modules([], pausable: :all)

      assert prepared.js == []

      assert run_js(binary, [h: []], tmp_dir, prepared_other_modules: prepared) ==
               [{:ok, spawned}]
    end
  end

  describe "the :pausable option" do
    # The module tells which way it's compiled by who runs it: JS runs a plain function as the root
    # process, and a pausable one runs as a process of its own.
    @self_source """
    -module(bytecode_runner_test_pausable).
    -export([a/0, b/0]).
    a() -> self().
    b() -> {self()}.
    """

    @root {:js_term, :pid, "#PID<0.0.0>"}
    @spawned {:js_term, :pid, "#PID<0.3.0>"}

    test "is :listed by default", %{tmp_dir: tmp_dir} do
      source = """
      -module(bytecode_runner_test_default).
      -export([plain/0, waits/0]).
      plain() -> self().
      waits() -> receive after 5 -> self() end.
      """

      binary = compile_erlang(source)
      calls = [{:plain, []}, {:waits, []}]
      script_path = Path.join(tmp_dir, "run.mjs")

      results = run_js(binary, calls, tmp_dir)
      script = File.read!(script_path)

      assert [{:ok, @root}, {:ok, {:js_term, :pid, _text} = waiting_pid}] = results
      assert waiting_pid != @root

      assert run_js(binary, calls, tmp_dir, pausable: :listed) == results
      assert File.read!(script_path) == script
    end

    test "takes a list of functions, next to the listed ones", %{tmp_dir: tmp_dir} do
      source = """
      -module(bytecode_runner_test_list).
      -export([a/0, b/0, waits/0]).
      a() -> self().
      b() -> self().
      waits() -> receive after 5 -> done end.
      """

      calls = [{:a, []}, {:b, []}, {:waits, []}]
      pausable = [{:bytecode_runner_test_list, :a, 0}]

      assert run_js(compile_erlang(source), calls, tmp_dir, pausable: pausable) ==
               [{:ok, @spawned}, {:ok, @root}, {:ok, :done}]
    end

    test "takes :all", %{tmp_dir: tmp_dir} do
      binary = compile_erlang(@self_source)

      assert run_js(binary, [{:a, []}, {:b, []}], tmp_dir, pausable: :all) ==
               [{:ok, @spawned}, {:ok, {@spawned}}]
    end

    test ":all leaves out skipped functions", %{tmp_dir: tmp_dir} do
      setup_js = """
      Interpreter.defineErlangFunction("bytecode_runner_test_pausable", "b", 0, () => Type.atom("ported"));
      """

      assert run_js(compile_erlang(@self_source), [{:a, []}, {:b, []}], tmp_dir,
               skip: MapSet.new(b: 0),
               setup_js: setup_js,
               pausable: :all
             ) == [{:ok, @spawned}, {:ok, :ported}]
    end

    test ":all covers the other modules", %{tmp_dir: tmp_dir} do
      source = """
      -module(bytecode_runner_test_pausable_caller).
      -export([f/0]).
      f() -> {bytecode_runner_test_pausable:a()}.
      """

      assert run_js(compile_erlang(source), [{:f, []}], tmp_dir,
               other_modules: [compile_erlang(@self_source)],
               pausable: :all
             ) == [{:ok, {@spawned}}]
    end

    test "takes :listed", %{tmp_dir: tmp_dir} do
      source = """
      -module(bytecode_runner_test_listed).
      -export([caller/1, loop/1, plain/0, ported/1, ported_caller/1]).
      caller(F) -> {bytecode_runner_test_listed_other:call(F)}.
      loop(0) -> self();
      loop(N) -> loop(N - 1).
      plain() -> {self()}.
      ported(F) -> F().
      ported_caller(F) -> {ported(F), self()}.
      """

      other_source = """
      -module(bytecode_runner_test_listed_other).
      -export([call/1]).
      call(0) -> self();
      call(F) -> F().
      """

      setup_js = """
      Interpreter.defineErlangFunction("bytecode_runner_test_listed", "ported", 1, () => Type.atom("ported"));
      """

      calls = [{:caller, [0]}, {:loop, [2]}, {:plain, []}, {:ported_caller, [0]}]

      assert [
               {:ok, {{:js_term, :pid, caller_pid}}},
               {:ok, {:js_term, :pid, loop_pid}},
               {:ok, {@root}},
               {:ok, {:ported, @root}}
             ] =
               run_js(compile_erlang(source), calls, tmp_dir,
                 other_modules: [compile_erlang(other_source)],
                 pausable: :listed,
                 setup_js: setup_js,
                 skip: MapSet.new(ported: 1)
               )

      {:js_term, :pid, root_pid} = @root

      assert caller_pid != root_pid
      assert loop_pid != root_pid
    end

    test ":listed waits for a port that replaces a function of another module", %{
      tmp_dir: tmp_dir
    } do
      source = """
      -module(bytecode_runner_test_listed_port).
      -export([f/1]).
      f(X) -> {bytecode_runner_test_listed_port_other:port(X)}.
      """

      other_source = """
      -module(bytecode_runner_test_listed_port_other).
      -export([port/1]).
      port(X) -> X.
      """

      setup_js = """
      Interpreter.defineWaitingPort("bytecode_runner_test_listed_port_other", "port", 1, async (_term) => {
        return Type.atom("ported");
      });
      """

      port_mfa = {:bytecode_runner_test_listed_port_other, :port, 1}

      assert run_js(compile_erlang(source), [{:f, [:a]}], tmp_dir,
               other_modules: [compile_erlang(other_source)],
               pausable: :listed,
               ported: [port_mfa],
               setup_js: setup_js,
               waiting_ports: [port_mfa]
             ) == [{:ok, {:ported}}]
    end

    test "a made-up fun in the args comes back", %{tmp_dir: tmp_dir} do
      fun = MadeFun.build(1, {{:value, 1}})

      assert [{:ok, {:js_term, :anonymous_function, _text}}] =
               run_js(compile_erlang(@identity_source), [{:id, [fun]}], tmp_dir, pausable: :all)
    end

    test "an error, a JS error and a missing function come back", %{tmp_dir: tmp_dir} do
      source = """
      -module(bytecode_runner_test_pausable_errors).
      -export([e/1, js/0, m/0]).
      e(X) -> {erlang:error(X)}.
      js() -> bytecode_runner_test_js:throws().
      m() -> calendar:local_time().
      """

      setup_js = """
      Interpreter.defineErlangFunction("bytecode_runner_test_js", "throws", 0, () => {
        throw new Error("broke");
      });
      """

      assert run_js(compile_erlang(source), [{:e, [:a]}, {:js, []}, {:m, []}], tmp_dir,
               setup_js: setup_js,
               pausable: :all
             ) == [
               {:error, :error, :a},
               {:crash, "Error: broke"},
               {:missing, {:calendar, :local_time, 0}}
             ]
    end

    test "an exit signal that ends the call's process gives an exit, like on the BEAM, with or without pausable code",
         %{tmp_dir: tmp_dir} do
      source = """
      -module(bytecode_runner_test_exit_signal).
      -export([f/0, g/0]).
      f() -> {bytecode_runner_test_js:exit_self()}.
      g() -> ok.
      """

      setup_js = """
      Interpreter.defineErlangFunction("bytecode_runner_test_js", "exit_self", 0, () => {
        const process = Scheduler.current();
        Scheduler.exitSignal(process.pid, process, Type.atom("my_reason"), "exit");
      });
      """

      binary = compile_erlang(source)
      calls = [{:f, []}, {:g, []}]
      expected = [{:error, :exit, :my_reason}, {:ok, :ok}]

      opts = [ported: [{:bytecode_runner_test_js, :exit_self, 0}], setup_js: setup_js]

      assert run_js(binary, calls, tmp_dir, opts) == expected
      assert run_js(binary, calls, tmp_dir, [{:pausable, :all} | opts]) == expected
    end

    test "a process that a timer wakes ends its call", %{tmp_dir: tmp_dir} do
      source = """
      -module(bytecode_runner_test_pausable_timer).
      -export([f/0]).
      f() -> receive after 5 -> done end.
      """

      assert run_js(compile_erlang(source), [{:f, []}, {:f, []}], tmp_dir, pausable: :all) ==
               [{:ok, :done}, {:ok, :done}]
    end

    test "a process that promises wake ends its call", %{tmp_dir: tmp_dir} do
      source = """
      -module(bytecode_runner_test_pausable_promise).
      -export([f/1, g/1]).
      f(Term) -> {bytecode_runner_test_js:later(Term), bytecode_runner_test_js:later(b)}.
      g(Term) -> {bytecode_runner_test_js:fails(Term), b}.
      """

      # No timer is pending while the process waits for later/1.
      setup_js = """
      Interpreter.defineWaitingPort("bytecode_runner_test_js", "later", 1, async (term) => {
        for (let i = 0; i < 5; i++) await new Promise((resolve) => setImmediate(resolve));
        return term;
      });

      Interpreter.defineWaitingPort("bytecode_runner_test_js", "fails", 1, async (_term) => {
        throw new Error("my_message");
      });
      """

      assert run_js(compile_erlang(source), [{:f, [:a]}, {:g, [:a]}, {:f, [:c]}], tmp_dir,
               pausable: :all,
               setup_js: setup_js,
               waiting_ports: [
                 {:bytecode_runner_test_js, :later, 1},
                 {:bytecode_runner_test_js, :fails, 1}
               ]
             ) == [{:ok, {:a, :b}}, {:crash, "Error: my_message"}, {:ok, {:c, :b}}]
    end

    test "a process that another process's promise wakes ends its call", %{tmp_dir: tmp_dir} do
      source = """
      -module(bytecode_runner_test_pausable_other_promise).
      -export([f/0]).
      f() ->
        Self = self(),
        spawn(fun() -> Self ! bytecode_runner_test_js:later(a) end),
        receive Term -> Term end.
      """

      # No timer is pending while the spawned process waits for later/1.
      setup_js = """
      Interpreter.defineWaitingPort("bytecode_runner_test_js", "later", 1, async (term) => {
        for (let i = 0; i < 10_000; i++) await new Promise((resolve) => setImmediate(resolve));
        return term;
      });
      """

      assert run_js(compile_erlang(source), [{:f, []}], tmp_dir,
               pausable: :all,
               setup_js: setup_js,
               waiting_ports: [{:bytecode_runner_test_js, :later, 1}]
             ) == [{:ok, :a}]
    end

    test "a process left waiting crashes its call only", %{tmp_dir: tmp_dir} do
      # Entered as a pausable function would be, but it waits for nothing.
      setup_js = """
      Interpreter.definePausableFunction("bytecode_runner_test_pausable", "a", 0, () => Scheduler.pause(() => null));
      """

      assert run_js(compile_erlang(@self_source), [{:a, []}, {:b, []}], tmp_dir,
               setup_js: setup_js
             ) == [
               {:crash, "Error: the call's process is waiting, with nothing left to run"},
               {:ok, {@root}}
             ]
    end
  end

  describe "assert_runs_like_beam/4 with pausable code" do
    # Gives another result when it runs in a spawned process, as pausable code does.
    @differing_source """
    -module(bytecode_runner_test_second_run).
    -export([f/0]).
    f() -> bytecode_runner_test_second_run_js:g().
    """

    @differing_setup_js """
    Interpreter.defineErlangFunction("bytecode_runner_test_second_run_js", "g", 0, () =>
      Type.atom(Scheduler.state.process === null ? "same" : "different"),
    );
    """

    defp differing_module do
      compile_erlang("""
      -module(bytecode_runner_test_second_run_js).
      -export([g/0]).
      g() -> same.
      """)
    end

    defp assert_differing_runs(source, tmp_dir, opts \\ []) do
      load_beam(differing_module())

      assert_runs_like_beam(
        source,
        [{:f, []}],
        tmp_dir,
        [setup_js: @differing_setup_js] ++ opts
      )
    end

    test "runs the calls again as pausable code", %{tmp_dir: tmp_dir} do
      assert_raise ExUnit.AssertionError,
                   ~r/gave \{:ok, :different\} on JS as pausable code and \{:ok, :same\} on the BEAM/,
                   fn -> assert_differing_runs(@differing_source, tmp_dir) end
    end

    test "leaves the second run out with pausable: :listed", %{tmp_dir: tmp_dir} do
      assert_differing_runs(@differing_source, tmp_dir, pausable: :listed)
    end

    test "runs the calls once with modules prepared as pausable", %{tmp_dir: tmp_dir} do
      prepared = prepare_other_modules([], pausable: :all)

      assert_raise ExUnit.AssertionError,
                   ~r/gave \{:ok, :different\} on JS as pausable code and \{:ok, :same\} on the BEAM/,
                   fn ->
                     assert_differing_runs(@differing_source, tmp_dir,
                       prepared_other_modules: prepared
                     )
                   end

      script =
        tmp_dir
        |> Path.join("run.mjs")
        |> File.read!()

      assert length(String.split(script, "await runCalls(")) == 2
    end
  end

  test "instruction_keys/1 lists the instructions without module_info/0,1" do
    keys = instruction_keys(compile_erlang(@identity_source))

    assert :return in keys
    refute :call_ext_only in keys
  end

  test "a raised error comes back as its kind and value", %{tmp_dir: tmp_dir} do
    families = [Ending, Instructions.Calls]

    assert run_js(ending_beam_file(:clause_fail), [{:f, [7]}], tmp_dir, families: families) == [
             {:error, :error, :function_clause}
           ]
  end

  test "assert_runs_like_beam/4 matches errors by kind and reason", %{tmp_dir: tmp_dir} do
    source = """
    -module(bytecode_runner_test_raise).
    -export([e/1, t/1]).
    e(X) -> erlang:error({wrapped, X}).
    t(X) -> throw(X).
    """

    assert_runs_like_beam(source, [{:e, [1]}, {:t, [[2]]}], tmp_dir)
  end

  test "assert_runs_like_beam/4 fails on errors of another reason", %{tmp_dir: tmp_dir} do
    source = """
    -module(bytecode_runner_test_reason).
    -export([e/1]).
    e(X) -> erlang:error(X).
    """

    # Swaps the reason on JS only.
    setup_js = """
    Interpreter.defineErlangFunction("bytecode_runner_test_reason", "e", 1, (x0) => Erlang["error/1"](Type.atom("other")));
    """

    assert_raise ExUnit.AssertionError, ~r/gave \{:error, :error, :other, nil\} on JS/, fn ->
      assert_runs_like_beam(source, [{:e, [:mine]}], tmp_dir, setup_js: setup_js)
    end
  end

  describe "assert_runs_like_beam/4 with a BEAM error" do
    @errors_source """
    -module(bytecode_runner_test_errors).
    -export([fail/1, fail_with_cause/1]).
    fail(Reason) -> erlang:error(Reason).
    fail_with_cause(Cause) -> erlang:error(badarg, [Cause], [{error_info, \#{cause => Cause}}]).
    """

    test "passes for the same badarg", %{tmp_dir: tmp_dir} do
      assert_runs_like_beam(@errors_source, [{:fail, [:badarg]}], tmp_dir)
    end

    test "passes for the same custom reason", %{tmp_dir: tmp_dir} do
      assert_runs_like_beam(@errors_source, [{:fail, [{:my_reason, [1, 2.0]}]}], tmp_dir)
    end

    test "passes for the same error_info", %{tmp_dir: tmp_dir} do
      assert_runs_like_beam(@errors_source, [{:fail_with_cause, [:my_cause]}], tmp_dir)
    end

    test "fails for a different reason on JS", %{tmp_dir: tmp_dir} do
      setup_js = """
      Interpreter.defineErlangFunction("bytecode_runner_test_errors", "fail", 1, (x0) => {
        throw new HologramBoxedError(Type.atom("other_reason"));
      });
      """

      assert_raise ExUnit.AssertionError, ~r/other_reason/, fn ->
        assert_runs_like_beam(@errors_source, [{:fail, [:badarg]}], tmp_dir, setup_js: setup_js)
      end
    end

    test "decodes a native record in the error_info on JS", %{tmp_dir: tmp_dir} do
      definition_js =
        ~s/Type.nativeRecordDefinition(Type.atom("m"), Type.atom("r"), false, [Type.atom("a")])/

      setup_js = """
      Interpreter.defineErlangFunction("bytecode_runner_test_errors", "fail", 1, (x0) =>
        Interpreter.raiseBitstringConstructionError(
          1,
          "integer",
          "type",
          Type.nativeRecord(#{definition_js}, [Type.integer(1)]),
        ),
      );
      """

      assert_raise ExUnit.AssertionError,
                   ~r/cause: \{1, :integer, :type, (\{:js_term, :native_record, ")?#m:r\{a = 1\}/,
                   fn ->
                     assert_runs_like_beam(@errors_source, [{:fail, [:badarg]}], tmp_dir,
                       setup_js: setup_js
                     )
                   end
    end

    test "fails for a different error_info on JS", %{tmp_dir: tmp_dir} do
      setup_js = """
      Interpreter.defineErlangFunction("bytecode_runner_test_errors", "fail", 1, (x0) =>
        Interpreter.raiseBitstringConstructionError(1, "integer", "type", x0),
      );
      """

      assert_raise ExUnit.AssertionError, ~r/format_bs_fail/, fn ->
        assert_runs_like_beam(@errors_source, [{:fail, [:badarg]}], tmp_dir, setup_js: setup_js)
      end
    end
  end

  if String.to_integer(System.otp_release()) >= 29 do
    describe "native records" do
      test "round-trip through a compiled identity function", %{tmp_dir: tmp_dir} do
        module = :bytecode_runner_test_records
        point = :records.create(module, :point, [x: 1, y: -2.5], %{is_exported: true})
        hidden = :records.create(module, :hidden, [a: "abc"], %{is_exported: false})
        empty = :records.create(module, :empty, [], %{is_exported: true})
        outer = :records.create(module, :outer, [inner: point, tag: :t], %{is_exported: false})

        values = [point, hidden, empty, [point, 1, hidden], %{key: point, other: [empty]}, outer]

        assert_runs_like_beam(@identity_source, Enum.map(values, &{:id, [&1]}), tmp_dir)
      end

      # erlc and Elixir never make a record a BEAM literal, Core Erlang does.
      test "a record literal gives the same record on the BEAM and on JS", %{tmp_dir: tmp_dir} do
        module = :bytecode_runner_test_record_literal
        point = :records.create(module, :point, [x: 1, y: {2, :a}], %{is_exported: true})

        fun_name = :cerl.c_fname(:f, 0)
        body = :cerl.abstract(point)
        fun = :cerl.c_fun([], body)
        module_name = :cerl.c_atom(module)
        core_module = :cerl.c_module(module_name, [fun_name], [], [{fun_name, fun}])

        {:ok, ^module, binary} = :compile.forms(core_module, [:from_core, :binary])

        assert run_beam(binary, [{:f, []}]) == [{:ok, point}]
        assert run_js(binary, [{:f, []}], tmp_dir) == [{:ok, point}]
      end

      test "a record built from the registered definition and defaults", %{tmp_dir: tmp_dir} do
        module = :bytecode_runner_test_record_entry

        source = """
        -module(bytecode_runner_test_record_entry).
        -export([id/1]).
        -export_record([point]).
        -record #point{x = 0, y}.
        id(X) -> X.
        """

        record_js = """
        (() => {
          const entry = Interpreter.nativeRecordEntry("bytecode_runner_test_record_entry", "point");
          return Type.nativeRecord(entry.definition, [entry.defaults[0], Type.integer(5n)]);
        })()\
        """

        assert run_js(compile_erlang(source), [{:id, [{:js, record_js}]}], tmp_dir) == [
                 {:ok, :records.create(module, :point, [x: 0, y: 5], %{is_exported: true})}
               ]
      end

      test "records of other modules are registered on the client", %{tmp_dir: tmp_dir} do
        module = :bytecode_runner_test_other_records

        other_binary =
          compile_erlang("""
          -module(bytecode_runner_test_other_records).
          -export([]).
          -record #point{x = 0, y}.
          """)

        record_js = """
        (() => {
          const entry = Interpreter.nativeRecordEntry("bytecode_runner_test_other_records", "point");
          return Type.nativeRecord(entry.definition, [entry.defaults[0], Type.integer(5n)]);
        })()\
        """

        assert run_js(compile_erlang(@identity_source), [{:id, [{:js, record_js}]}], tmp_dir,
                 other_modules: [other_binary]
               ) == [
                 {:ok, :records.create(module, :point, [x: 0, y: 5], %{is_exported: false})}
               ]
      end
    end
  end

  test "a JS exception that isn't a raised error crashes its call only", %{tmp_dir: tmp_dir} do
    beam_file = %{
      ending_beam_file(:js_throw)
      | exports: MapSet.new([{:f, 1}, {:g, 1}]),
        functions: [
          hd(ending_beam_file(:js_throw).functions),
          %{name: :g, arity: 1, entry: 2, fail: 1, location: nil, body: [:return]}
        ]
    }

    assert run_js(beam_file, [{:f, [7]}, {:g, [8]}], tmp_dir,
             families: [Ending, Instructions.Calls]
           ) == [
             {:crash, "Error: compiled code broke"},
             {:ok, 8}
           ]
  end

  test "a thrown value that can't be formatted crashes its call only", %{tmp_dir: tmp_dir} do
    setup_js = """
    Interpreter.defineErlangFunction("bytecode_runner_test_identity", "id", 1, (x0) => {
      if (x0.value === "bad") throw Object.create(null);
      return x0;
    });
    """

    assert run_js(compile_erlang(@identity_source), [{:id, [:bad]}, {:id, [:a]}], tmp_dir,
             setup_js: setup_js
           ) == [{:crash, "unformattable thrown value"}, {:ok, :a}]
  end

  test "a rejected promise a call wasn't expected to return crashes its call only", %{
    tmp_dir: tmp_dir
  } do
    setup_js = """
    Interpreter.defineErlangFunction("bytecode_runner_test_identity", "id", 1, (x0) => {
      if (x0.value === "bad") return Promise.reject(new Error("rejected"));
      return x0;
    });
    """

    assert [{:crash, _text}, {:ok, :a}] =
             run_js(compile_erlang(@identity_source), [{:id, [:bad]}, {:id, [:a]}], tmp_dir,
               setup_js: setup_js
             )
  end

  test "assert_runs_like_beam/4 flunks on a function_clause error that names no function", %{
    tmp_dir: tmp_dir
  } do
    source = """
    -module(bytecode_runner_test_bare_clause).
    -export([nth/1]).
    nth(List) -> lists:nth(1, List).
    """

    setup_js = """
    Interpreter.defineErlangFunction("lists", "nth", 2, (n, list) => Erlang["error/1"](Type.atom("function_clause")));
    """

    assert_raise ExUnit.AssertionError,
                 ~r/gave \{:error, :error, :function_clause, nil\} on JS/,
                 fn ->
                   assert_runs_like_beam(source, [{:nth, [[]]}], tmp_dir, setup_js: setup_js)
                 end
  end

  test "assert_runs_like_beam/4 flunks on a call reaching a stub the BEAM can't call either", %{
    tmp_dir: tmp_dir
  } do
    # A module whose on_load fails lists h/0 in its BEAM file, but the BEAM can't call it.
    failing =
      compile_erlang("""
      -module(bytecode_runner_test_failing_load).
      -export([h/0]).
      -on_load(init/0).
      init() -> error.
      h() -> ok.
      """)

    code_dir = Path.join(tmp_dir, "code")
    code_path = String.to_charlist(code_dir)
    File.mkdir_p!(code_dir)

    code_dir
    |> Path.join("bytecode_runner_test_failing_load.beam")
    |> File.write!(failing)

    source = """
    -module(bytecode_runner_test_stubbed_undef).
    -export([f/0]).
    f() -> bytecode_runner_test_failing_load:h().
    """

    assert :code.add_patha(code_path) == true

    try do
      assert_raise ExUnit.AssertionError, ~r/didn't run on JS: \{:missing/, fn ->
        assert_runs_like_beam(source, [{:f, []}], tmp_dir)
      end
    after
      :code.del_path(code_path)
    end
  end

  test "compile_erlang/2 returns the binary when the options ask for warnings" do
    assert {:ok, {:bytecode_runner_test_identity, _chunks}} =
             @identity_source
             |> compile_erlang([:return_warnings])
             |> :beam_lib.chunks([])
  end

  test "a thrown value whose class can't be checked crashes its call only", %{tmp_dir: tmp_dir} do
    setup_js = """
    Interpreter.defineErlangFunction("bytecode_runner_test_identity", "id", 1, (x0) => {
      if (x0.value === "bad") {
        const {proxy, revoke} = Proxy.revocable({}, {});
        revoke();
        throw proxy;
      }

      return x0;
    });
    """

    assert run_js(compile_erlang(@identity_source), [{:id, [:bad]}, {:id, [:a]}], tmp_dir,
             setup_js: setup_js
           ) == [{:crash, "unclassifiable thrown value"}, {:ok, :a}]
  end

  test "a result JSON can't serialize crashes its call only", %{tmp_dir: tmp_dir} do
    setup_js = """
    Interpreter.defineErlangFunction("bytecode_runner_test_identity", "id", 1, (x0) => {
      if (x0.value === "bad") return {type: "atom", value: 1n};
      return x0;
    });
    """

    assert [{:crash, "unserializable result: TypeError: " <> _message}, {:ok, :a}] =
             run_js(compile_erlang(@identity_source), [{:id, [:bad]}, {:id, [:a]}], tmp_dir,
               setup_js: setup_js
             )
  end

  test "a result Elixir can't decode crashes its call only", %{tmp_dir: tmp_dir} do
    setup_js = """
    Interpreter.defineErlangFunction("bytecode_runner_test_identity", "id", 1, (x0) => {
      if (x0.value === "bad") return {type: "atom", value: 1};
      return x0;
    });
    """

    assert [{:crash, "undecodable result: " <> _message}, {:ok, :a}] =
             run_js(compile_erlang(@identity_source), [{:id, [:bad]}, {:id, [:a]}], tmp_dir,
               setup_js: setup_js
             )
  end

  test "a boxed error that can't be encoded crashes its call only", %{tmp_dir: tmp_dir} do
    setup_js = """
    Interpreter.defineErlangFunction("bytecode_runner_test_identity", "id", 1, (x0) => {
      if (x0.value === "bad") throw new HologramBoxedError(Type.atom("error"), {});
      return x0;
    });
    """

    assert run_js(compile_erlang(@identity_source), [{:id, [:bad]}, {:id, [:a]}], tmp_dir,
             setup_js: setup_js
           ) == [
             {:crash, "unencodable boxed error: Error: not a term: [object Object]"},
             {:ok, :a}
           ]
  end

  test "a call reaching an import the client lacks gives missing", %{tmp_dir: tmp_dir} do
    source = """
    -module(bytecode_runner_test_missing).
    -export([usort/1, id/1]).
    usort(X) -> lists:usort(X).
    id(X) -> X.
    """

    assert run_js(compile_erlang(source), [{:usort, [[2, 1]]}, {:id, [:a]}], tmp_dir) == [
             {:missing, {:lists, :usort, 1}},
             {:ok, :a}
           ]
  end

  test "function_exported/3 reports a stubbed import the client lacks as absent", %{
    tmp_dir: tmp_dir
  } do
    source = """
    -module(bytecode_runner_test_exported).
    -export([usort/1, exported/0]).
    usort(X) -> lists:usort(X).
    exported() -> erlang:function_exported(lists, usort, 1).
    """

    assert run_js(compile_erlang(source), [{:exported, []}], tmp_dir) == [{:ok, false}]
  end

  test "a stub hides from function_exported/3 no function whose module and name join the same way",
       %{tmp_dir: tmp_dir} do
    stubbed =
      compile_erlang("-module('bytecode_runner_test:joined').\n-export([c/0]).\nc() -> ok.")

    {:module, _module} =
      :code.load_binary(:"bytecode_runner_test:joined", ~c"joined.beam", stubbed)

    source = """
    -module(bytecode_runner_test_joiner).
    -export([exported/0]).
    exported() -> erlang:function_exported(bytecode_runner_test, 'joined:c', 0).
    """

    setup_js = """
    Interpreter.defineErlangFunction("bytecode_runner_test", "joined:c", 0, () => Type.atom("ok"));
    """

    try do
      assert run_js(compile_erlang(source), [{:exported, []}], tmp_dir,
               setup_js: setup_js,
               missing: [{:"bytecode_runner_test:joined", :c, 0}]
             ) == [{:ok, true}]
    after
      :code.purge(:"bytecode_runner_test:joined")
      :code.delete(:"bytecode_runner_test:joined")
    end
  end

  test "an import on the code path gives missing without being loaded", %{tmp_dir: tmp_dir} do
    code_dir = Path.join(tmp_dir, "code")
    code_path = String.to_charlist(code_dir)
    File.mkdir_p!(code_dir)

    binary =
      compile_erlang("-module(bytecode_runner_test_unloaded).\n-export([g/0]).\ng() -> ok.")

    code_dir
    |> Path.join("bytecode_runner_test_unloaded.beam")
    |> File.write!(binary)

    caller =
      compile_erlang("""
      -module(bytecode_runner_test_caller).
      -export([f/0]).
      f() -> bytecode_runner_test_unloaded:g().
      """)

    assert :code.add_patha(code_path) == true

    try do
      assert run_js(caller, [{:f, []}], tmp_dir) == [
               {:missing, {:bytecode_runner_test_unloaded, :g, 0}}
             ]

      assert :code.is_loaded(:bytecode_runner_test_unloaded) == false
    after
      :code.purge(:bytecode_runner_test_unloaded)
      :code.delete(:bytecode_runner_test_unloaded)
      :code.del_path(code_path)
    end
  end

  # A handcrafted erts_debug module makes a local call to a C function that only inspects the BEAM's
  # memory, so the client has no reason to port it.
  test "a local call to a C function the client lacks gives missing", %{tmp_dir: tmp_dir} do
    beam_file = %BeamFile{
      module: :erts_debug,
      exports: MapSet.new([{:caller, 1}]),
      functions: [
        %{
          name: :caller,
          arity: 1,
          entry: 2,
          fail: 1,
          location: nil,
          body: [{:call_only, 1, {:erts_debug, :size_shared, 1}}]
        }
      ]
    }

    assert run_js(beam_file, [{:caller, [[]]}], tmp_dir, families: [Instructions.Calls]) ==
             [{:missing, {:erts_debug, :size_shared, 1}}]
  end

  test "a local call to a C function with a BEAM stub body gives missing", %{tmp_dir: tmp_dir} do
    beam_file = %BeamFile{
      module: :erts_debug,
      exports: MapSet.new([{:caller, 1}]),
      functions: [
        %{
          name: :caller,
          arity: 1,
          entry: 2,
          fail: 1,
          location: nil,
          body: [{:call_only, 1, {:erts_debug, :size_shared, 1}}]
        },
        %{
          name: :size_shared,
          arity: 1,
          entry: 4,
          fail: 3,
          location: nil,
          body: [{:move, {:atom, false}, {:x, 0}}, :return]
        }
      ]
    }

    assert run_js(beam_file, [{:caller, [[]]}], tmp_dir,
             families: [Instructions.Calls, Instructions.Moves]
           ) == [{:missing, {:erts_debug, :size_shared, 1}}]
  end

  test "a literal that looks like a missing local function installs no stub for it", %{
    tmp_dir: tmp_dir
  } do
    beam_file = %BeamFile{
      module: :lists,
      exports: MapSet.new([{:caller, 0}]),
      functions: [
        %{
          name: :caller,
          arity: 0,
          entry: 2,
          fail: 1,
          location: nil,
          body: [{:move, {:literal, {:lists, :usort, 1}}, {:x, 0}}, :return]
        }
      ]
    }

    # Without a stub, the direct call finds no function, rather than one that reports missing.
    assert [{:ok, {:lists, :usort, 1}}, usort_result] =
             run_js(beam_file, [{:caller, []}, {:usort, [[1]]}], tmp_dir,
               families: [Instructions.Calls, Instructions.Moves]
             )

    refute match?({:missing, _mfa}, usort_result)
  end

  test "an import a plain module object and the BEAM lack raises undef", %{tmp_dir: tmp_dir} do
    source = """
    -module(bytecode_runner_test_plain).
    -export([f/0, exported/0]).
    f() -> lists:bytecode_runner_test_nowhere().
    exported() -> erlang:function_exported(lists, bytecode_runner_test_nowhere, 0).
    """

    assert [
             {:error, :error, :undef, [{:lists, :bytecode_runner_test_nowhere, [], []}]},
             {:ok, false}
           ] =
             run_js_with_stacktrace(compile_erlang(source), [{:f, []}, {:exported, []}], tmp_dir)
  end

  test "an import a plain module object and the BEAM lack runs the error handler the process sets",
       %{
         tmp_dir: tmp_dir
       } do
    source = """
    -module(bytecode_runner_test_handler).
    -export([direct/0, tail/0, undefined_function/3]).
    direct() -> set(), R = lists:bytecode_runner_test_nowhere(1), {R}.
    tail() -> set(), lists:bytecode_runner_test_nowhere(1).
    set() -> process_flag(error_handler, bytecode_runner_test_handler).
    undefined_function(M, F, Args) ->
      self() ! {answered, M, F, Args},
      receive {answered, _, _, _} = Message -> Message end.
    """

    beam_file = compile_erlang(source)
    calls = [{:direct, []}, {:tail, []}]
    answer = {:answered, :lists, :bytecode_runner_test_nowhere, [1]}

    assert run_js(beam_file, calls, tmp_dir, pausable: :listed) == [
             {:ok, {answer}},
             {:ok, answer}
           ]
  end

  test "an import a plain module object and the BEAM lack runs an error handler in plain code", %{
    tmp_dir: tmp_dir
  } do
    source = """
    -module(bytecode_runner_test_plain_handler).
    -export([f/0, undefined_function/3]).
    f() ->
      process_flag(error_handler, bytecode_runner_test_plain_handler),
      R = lists:bytecode_runner_test_nowhere(1),
      {R}.
    undefined_function(M, F, Args) -> {answered, M, F, Args}.
    """

    assert run_js(compile_erlang(source), [{:f, []}], tmp_dir) == [
             {:ok, {{:answered, :lists, :bytecode_runner_test_nowhere, [1]}}}
           ]
  end

  test "an import of a module the BEAM lacks leaves code:ensure_loaded/1 not finding the module",
       %{
         tmp_dir: tmp_dir
       } do
    source = """
    -module(bytecode_runner_test_ensure).
    -export([f/0, loaded/0]).
    f() -> bytecode_runner_test_nodep:f().
    loaded() -> code:ensure_loaded(bytecode_runner_test_nodep).
    """

    assert run_js(compile_erlang(source), [{:loaded, []}], tmp_dir) == [{:ok, {:error, :nofile}}]
  end

  test "a call to a module with no functions raises undef", %{tmp_dir: tmp_dir} do
    assert [{:error, :error, :undef, [{:bytecode_runner_test_empty, :f, [], []}]}] =
             run_js_with_stacktrace(
               compile_erlang("-module(bytecode_runner_test_empty).\n-export([])."),
               [{:f, []}],
               tmp_dir
             )
  end

  test "a stub for a module the client lacks leaves its other functions raising undef", %{
    tmp_dir: tmp_dir
  } do
    source = """
    -module(bytecode_runner_test_no_module).
    -export([new/0, other/0]).
    new() -> queue:new().
    other() -> apply(queue, bytecode_runner_test_nowhere, []).
    """

    assert [
             {:missing, {:queue, :new, 0}},
             {:error, :error, :undef, [{:queue, :bytecode_runner_test_nowhere, [], []}]}
           ] = run_js_with_stacktrace(compile_erlang(source), [{:new, []}, {:other, []}], tmp_dir)
  end

  test "an import the BEAM lacks isn't stubbed and raises undef", %{tmp_dir: tmp_dir} do
    source = """
    -module(bytecode_runner_test_undef).
    -export([f/0]).
    f() -> bytecode_runner_test_undef:h().
    h() -> a.
    """

    binary = compile_erlang(source)
    assert [{:error, :error, :undef}] = run_beam(binary, [{:f, []}])

    assert [{:error, :error, :undef, [{:bytecode_runner_test_undef, :h, [], []}]}] =
             run_js_with_stacktrace(binary, [{:f, []}], tmp_dir)
  end

  test "a call to a module the BEAM lacks raises undef", %{tmp_dir: tmp_dir} do
    source = """
    -module(bytecode_runner_test_absent_module).
    -export([f/0]).
    f() -> bytecode_runner_test_nowhere:h().
    """

    binary = compile_erlang(source)
    assert [{:error, :error, :undef}] = run_beam(binary, [{:f, []}])

    assert [{:error, :error, :undef, [{:bytecode_runner_test_nowhere, :h, [], []}]}] =
             run_js_with_stacktrace(binary, [{:f, []}], tmp_dir)
  end

  test "run_beam/3 runs an OTP module without loading it again" do
    {:ordsets, binary, _file} = :code.get_object_code(:ordsets)

    assert run_beam(binary, [{:from_list, [[2, 1, 2]]}]) == [{:ok, [1, 2]}]
  end

  test "run_beam/3 runs the on_load function of a module on the code path once", %{
    tmp_dir: tmp_dir
  } do
    binary =
      compile_erlang("""
      -module(bytecode_runner_test_on_load).
      -export([f/0]).
      -on_load(init/0).
      init() -> bytecode_runner_test_on_load_probe ! on_load, ok.
      f() -> a.
      """)

    tmp_dir
    |> Path.join("bytecode_runner_test_on_load.beam")
    |> File.write!(binary)

    code_dir = String.to_charlist(tmp_dir)
    assert :code.add_patha(code_dir) == true
    Process.register(self(), :bytecode_runner_test_on_load_probe)

    try do
      assert run_beam(binary, [{:f, []}]) == [{:ok, :a}]
      assert_received :on_load
      refute_received :on_load

      assert run_beam(binary, [{:f, []}]) == [{:ok, :a}]
      refute_received :on_load
    after
      :code.purge(:bytecode_runner_test_on_load)
      :code.delete(:bytecode_runner_test_on_load)
      :code.del_path(code_dir)
    end
  end

  test "run_beam/3 refuses other code for a sticky module" do
    binary = compile_erlang("-module(ordsets).\n-export([f/0]).\nf() -> a.\n")

    assert_raise ArgumentError, ~r/sticky module :ordsets/, fn -> run_beam(binary, [{:f, []}]) end
  end

  # Nothing else in the suite reads pool's code from the code path, which this test changes.
  test "run_beam/3 refuses other code for a sticky module that is that code on the code path", %{
    tmp_dir: tmp_dir
  } do
    Code.ensure_loaded!(:pool)
    binary = compile_erlang("-module(pool).\n-export([f/0]).\nf() -> a.\n")
    beam_path = Path.join(tmp_dir, "pool.beam")
    File.write!(beam_path, binary)
    code_dir = String.to_charlist(tmp_dir)
    assert :code.add_patha(code_dir) == true

    try do
      assert {:pool, ^binary, _file} = :code.get_object_code(:pool)
      assert_raise ArgumentError, ~r/sticky module :pool/, fn -> run_beam(binary, [{:f, []}]) end
    after
      :code.del_path(code_dir)
    end
  end

  # Nothing else in the suite loads win32reg, and the VM reports a module as sticky only once
  # it's loaded.
  test "run_beam/3 refuses other code for a sticky module that isn't loaded yet" do
    binary = compile_erlang("-module(win32reg).\n-export([f/0]).\nf() -> a.\n")

    assert_raise ArgumentError, ~r/sticky module :win32reg/, fn ->
      run_beam(binary, [{:f, []}])
    end

    assert {:file, path} = :code.is_loaded(:win32reg)
    assert is_list(path)
  end

  test "run_beam/3 runs a preloaded module given as its BEAM file" do
    {:erlang, binary, _file} = :code.get_object_code(:erlang)

    assert run_beam(binary, [{:binary_to_integer, ["12"]}]) == [{:ok, 12}]
    assert :code.which(:erlang) == :preloaded
  end

  test "run_beam/3 refuses other code for a preloaded module" do
    binary = compile_erlang("-module(erlang).\n-export([f/0]).\nf() -> a.\n")

    assert_raise ArgumentError, ~r/sticky module :erlang/, fn -> run_beam(binary, [{:f, []}]) end
  end

  test "run_beam_with_stacktrace/3 gives the stacktrace of an error" do
    binary = compile_erlang(@identity_source)

    assert [
             {:ok, :a},
             {:error, :error, :undef,
              [{:bytecode_runner_test_identity, :id, [], _location} | _frames]}
           ] =
             run_beam_with_stacktrace(binary, [{:id, [:a]}, {:id, []}])
  end

  describe "defined_in_minified?/5" do
    @minified_js ~s/(()=>{let e="a",n=I.defineErlangFunction(e,"f",1,t=>t);I.definePausableFunction(e,"g",2,n)})();/ <>
                   ~s/(()=>{let e="b",n=I.defineErlangFunction(e,"h",1,t=>t);I.defineErlangFunction(e,"i",1,n)})();/ <>
                   ~s/(()=>{I.defineErlangFunction("c","f",1,t=>t)})();/

    # The same with the short names a bundle declares, one of which starts with a dollar sign.
    @minified_short_js ~s/const{defineErlangFunction:$,definePausableFunction:r}=I,{atom:o}=T;/ <>
                         ~s/(()=>{let e="a",n=$(e,"f",1,t=>t);r(e,"g",2,n)})();/ <>
                         ~s/(()=>{let e="b",n=$(e,"h",1,t=>t);$(e,"i",1,n);x$(e,"j",1,n);x.r(e,"k",1)})();/ <>
                         ~s/(()=>{$("c","f",1,t=>t)})();/

    # As esbuild joins modules next to each other.
    @minified_joined_js ~s/const{defineErlangFunction:n}=I;/ <>
                          ~s/(()=>{let e="a";n(e,"f",1,t=>t)})(),(()=>{let e="b";n(e,"g",1,t=>t)})();/

    test "a module whose name is in a variable" do
      assert defined_in_minified?(@minified_js, "defineErlangFunction", :a, :f, 1)
      assert defined_in_minified?(@minified_js, "definePausableFunction", :a, "g", 2)
      assert defined_in_minified?(@minified_js, "defineErlangFunction", :b, :i, 1)
    end

    test "a module whose name is written in place" do
      assert defined_in_minified?(@minified_js, "defineErlangFunction", :c, :f, 1)
    end

    test "a defining function called by a short name" do
      assert defined_in_minified?(@minified_short_js, "defineErlangFunction", :a, :f, 1)
      assert defined_in_minified?(@minified_short_js, "definePausableFunction", :a, "g", 2)
      assert defined_in_minified?(@minified_short_js, "defineErlangFunction", :b, :i, 1)
      assert defined_in_minified?(@minified_short_js, "defineErlangFunction", :c, :f, 1)

      refute defined_in_minified?(@minified_short_js, "definePausableFunction", :a, :f, 1)
      refute defined_in_minified?(@minified_short_js, "defineErlangFunction", :a, :h, 1)
      refute defined_in_minified?(@minified_short_js, "defineErlangFunction", :b, :f, 1)
      refute defined_in_minified?(@minified_short_js, "defineErlangFunction", :b, :j, 1)
      refute defined_in_minified?(@minified_short_js, "definePausableFunction", :b, :k, 1)
    end

    test "modules joined with commas" do
      assert defined_in_minified?(@minified_joined_js, "defineErlangFunction", :a, :f, 1)
      assert defined_in_minified?(@minified_joined_js, "defineErlangFunction", :b, :g, 1)
      refute defined_in_minified?(@minified_joined_js, "defineErlangFunction", :a, :g, 1)
    end

    test "another defining function, function name, arity or module" do
      refute defined_in_minified?(@minified_js, "definePausableFunction", :a, :f, 1)
      refute defined_in_minified?(@minified_js, "defineErlangFunction", :a, :h, 1)
      refute defined_in_minified?(@minified_js, "defineErlangFunction", :a, :f, 2)
      refute defined_in_minified?(@minified_js, "defineErlangFunction", :b, :f, 1)
      refute defined_in_minified?(@minified_js, "defineErlangFunction", :d, :f, 1)
    end
  end

  test "compile_erlang/2 passes compile options" do
    source = """
    -module(bytecode_runner_test_spec).
    -export([id/1]).
    -spec id(atom()) -> atom().
    id(X) -> X.
    """

    without_debug_info = compile_erlang(source)
    with_debug_info = compile_erlang(source, [:debug_info])

    assert Code.Typespec.fetch_specs(without_debug_info) == :error
    assert {:ok, [{{:id, 1}, _spec}]} = Code.Typespec.fetch_specs(with_debug_info)
  end
end
