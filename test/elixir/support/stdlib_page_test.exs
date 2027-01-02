defmodule Hologram.Test.StdlibPageTest do
  use Hologram.Test.BasicCase, async: false

  import Hologram.Test.BytecodeRunner, only: [defined_in_minified?: 5]
  import Hologram.Test.StdlibPage

  alias Hologram.Test.BytecodeRunner
  alias Hologram.Test.Fixtures.Stdlib.FirstByName
  alias Hologram.Test.Fixtures.Stdlib.Helper
  alias Hologram.Test.Fixtures.Stdlib.Required
  alias Hologram.Test.Fixtures.Stdlib.SecondByName
  alias Hologram.Test.StdlibSuite

  # JS that runs before the calls, for the page with pausable execution on, where the steps run in
  # processes, and off, where they run in the root process.
  @page_modes ["", "ERTS.scheduler = null;"]

  @moduletag :skip_on_windows
  @moduletag :tmp_dir

  describe "build!/2" do
    test "defines an OTP suite's cases, its callbacks and what they call", %{tmp_dir: tmp_dir} do
      suite =
        @fixtures_dir
        |> Path.join("stdlib/fixture_SUITE.erl")
        |> StdlibSuite.compile_otp!(beam_dir(tmp_dir))

      on_exit(fn -> StdlibSuite.unload(suite) end)

      # No case makes a regex pattern, so there are no regex scripts.
      assert [{"functions", functions_js}, {"runner", _runner_js}] =
               build_and_read_scripts(suite, tmp_dir)

      for {module, name, arity} <-
            [{:fixture_SUITE, :helper, 0} | case_mfas(suite)] ++
              callback_mfas(suite) do
        assert defined_from_bytecode?(functions_js, module, name, arity)
      end
    end

    test "defines an ExUnit file's cases and what they call", %{tmp_dir: tmp_dir} do
      suite =
        @fixtures_dir
        |> Path.join("stdlib/ex_unit_cases.exs")
        |> StdlibSuite.compile_elixir!(beam_dir(tmp_dir))

      on_exit(fn -> StdlibSuite.unload(suite) end)

      scripts = build_and_read_scripts(suite, tmp_dir)
      {"functions", functions_js} = List.first(scripts)
      {"runner", runner_js} = List.last(scripts)

      ex_unit_mfas =
        for module <- [FirstByName, SecondByName],
            arity <- 0..2,
            do: {module, :__ex_unit__, arity}

      for {module, name, arity} <-
            [{Helper, :value, 0}, {Required, :value, 0} | case_mfas(suite)] ++ ex_unit_mfas do
        assert defined_from_bytecode?(functions_js, module, name, arity)
      end

      assert runner_js =~ ~s'defineFunctionClauseHeads("Code","ensure_compiled",1'

      # The modules that aren't the suite's come from bytecode too.
      assert defined_from_bytecode?(functions_js, ExUnit.Assertions, :assert, 2)
    end

    test "defines all the functions the called modules export", %{tmp_dir: tmp_dir} do
      suite = compile_case!("ok", tmp_dir)

      for {called, defined?} <- [{[], false}, {[:queue], true}] do
        [{"functions", functions_js} | _scripts] =
          build_and_read_scripts(%{suite | called: called}, Path.join(tmp_dir, "#{defined?}"))

        for {name, arity} <- [drop_r: 1, new: 0] do
          assert defined_from_bytecode?(functions_js, :queue, name, arity) == defined?
        end
      end
    end

    test "loads the code table's script before the runner when a case uses code loading",
         %{tmp_dir: tmp_dir} do
      scripts =
        ~s'false = erlang:check_old_code(my_module)'
        |> compile_case!(tmp_dir)
        |> build_and_read_scripts(tmp_dir)

      assert Enum.map(scripts, &elem(&1, 0)) == ["functions", "code_table", "runner"]
    end

    test "loads the code loader's script with the table's when a case loads a module",
         %{tmp_dir: tmp_dir} do
      scripts =
        ~s'false = erlang:has_prepared_code_on_load(make_ref())'
        |> compile_case!(tmp_dir)
        |> build_and_read_scripts(tmp_dir)

      assert Enum.map(scripts, &elem(&1, 0)) == [
               "functions",
               "code_loader",
               "code_table",
               "runner"
             ]
    end

    test "loads the regex scripts before the runner when a case makes a pattern",
         %{tmp_dir: tmp_dir} do
      scripts =
        ~s'{ok, _} = re:compile("a")'
        |> compile_case!(tmp_dir)
        |> build_and_read_scripts(tmp_dir)

      assert Enum.map(scripts, &elem(&1, 0)) == [
               "functions",
               "regex_compiler",
               "regex_engine",
               "regex_unicode",
               "runner"
             ]
    end
  end

  describe "openScope() and closeScope()" do
    test "give each callback and case the config of the innermost open scope", %{tmp_dir: tmp_dir} do
      functions_js = """
      init_per_suite: (config) => Type.list([Type.tuple([Type.atom("suite"), config])]),
      init_per_group: (name, config) => Type.list([name, config].map((term) => Type.tuple([term]))),
      end_per_group: (name, config) => Type.tuple([Type.atom("fail"), Type.list([name, config])]),
      end_per_suite: (config) => Type.tuple([Type.atom("fail"), config]),
      my_case: (config) => config,
      """

      callbacks = [init_per_suite: 1, end_per_suite: 1, init_per_group: 2, end_per_group: 2]

      calls = [
        ["openScope", nil],
        ["openScope", "outer"],
        ["openScope", "inner"],
        ["runCase", "my_case"],
        ["closeScope", "inner"],
        ["runCase", "my_case"],
        ["closeScope", "outer"],
        ["closeScope", nil],
        ["runCase", "my_case"]
      ]

      suite_config = [suite: [my_arg: 1]]
      outer_config = [{:outer}, {suite_config}]
      inner_config = [{:inner}, {outer_config}]

      assert run_calls(tmp_dir, calls, callbacks, functions_js) == [
               %{},
               %{},
               %{},
               %{"case" => {:ok, inner_config}},
               %{"end" => {:ok, {:fail, [:inner, inner_config]}}},
               %{"case" => {:ok, outer_config}},
               %{"end" => {:ok, {:fail, [:outer, outer_config]}}},
               %{"end" => {:ok, {:fail, suite_config}}},
               %{"case" => {:ok, [my_arg: 1]}}
             ]
    end

    test "keep the config when the suite has no callbacks", %{tmp_dir: tmp_dir} do
      calls = [
        ["openScope", nil],
        ["openScope", "my_group"],
        ["runCase", "my_case"],
        ["closeScope", "my_group"],
        ["closeScope", nil],
        ["runCase", "my_case"]
      ]

      answer = %{"case" => {:ok, [my_arg: 1]}}

      assert run_calls(tmp_dir, calls, [], "my_case: (config) => config") ==
               [%{}, %{}, answer, %{}, %{}, answer]
    end

    test "open the suite's scope with an empty priv_dir", %{tmp_dir: tmp_dir} do
      helpers_js = """
      #{opfs_js()}
      opfs.files.set("hologram_files", new Map([
        ["priv_dir", new Map([["my_dir", new Map([["my_file", "abc"]])], ["my_file", "abc"]])],
        ["other", "abc"],
      ]));
      """

      functions_js = """
      init_per_suite: (_config) => Type.tuple([Type.atom("files"), Type.bitstring(paths())]),
      """

      assert run_calls(tmp_dir, [["openScope", nil]], [init_per_suite: 1], functions_js,
               helpers_js: helpers_js,
               run_js: ~s'{privDir: "/$hologram/files/priv_dir"}'
             ) == [%{"init" => {:ok, {:files, "other priv_dir/"}}}]
    end

    test "leave the scope closed when the init callback gives no config", %{tmp_dir: tmp_dir} do
      functions_js = """
      init_per_suite: (_config) => Type.tuple([Type.atom("skip"), Type.atom("my_reason")]),
      init_per_group: (name, _config) => name === Type.atom("no_term") ? undefined : name,
      my_case: (config) => config,
      """

      calls = [
        ["openScope", nil],
        ["openScope", "no_term"],
        ["openScope", "no_list"],
        ["runCase", "my_case"]
      ]

      assert run_calls(tmp_dir, calls, [init_per_suite: 1, init_per_group: 2], functions_js) == [
               %{"init" => {:ok, {:skip, :my_reason}}},
               %{"init" => {:crash, "Error: not a term: undefined"}},
               %{"init" => {:ok, :no_list}},
               %{"case" => {:ok, [my_arg: 1]}}
             ]
    end

    test "take a config with any terms from init_per_group, but only pairs from init_per_suite",
         %{tmp_dir: tmp_dir} do
      functions_js = """
      init_per_suite: (_config) => Type.list([Type.tuple([Type.atom("my_flag")])]),
      init_per_group: (_name, _config) => Type.list([Type.tuple([Type.atom("my_flag")]), Type.atom("my_atom")]),
      my_case: (config) => config,
      """

      calls = [["openScope", nil], ["openScope", "my_group"], ["runCase", "my_case"]]

      assert run_calls(tmp_dir, calls, [init_per_suite: 1, init_per_group: 2], functions_js) == [
               %{"init" => {:ok, [{:my_flag}]}},
               %{},
               %{"case" => {:ok, [{:my_flag}, :my_atom]}}
             ]
    end

    test "report an end callback that returned a failure", %{tmp_dir: tmp_dir} do
      functions_js = """
      end_per_group: (name, _config) => Type.tuple([name, Type.atom("my_reason")]),
      """

      calls =
        Enum.flat_map(
          ["EXIT", "fail", "failed", "skip"],
          &[["openScope", &1], ["closeScope", &1]]
        )

      assert run_calls(tmp_dir, calls, [end_per_group: 2], functions_js) == [
               %{},
               %{"end" => {:ok, {:EXIT, :my_reason}}},
               %{},
               %{"end" => {:ok, {:fail, :my_reason}}},
               %{},
               %{"end" => {:ok, {:failed, :my_reason}}},
               %{},
               %{}
             ]
    end

    test "report an end callback that raised", %{tmp_dir: tmp_dir} do
      functions_js = """
      end_per_group: (name, _config) => name,
      """

      calls = [
        ["openScope", nil],
        ["openScope", "my_group"],
        ["closeScope", "my_group"],
        ["closeScope", nil]
      ]

      # end_per_suite is missing on the page.
      assert [%{}, %{}, group_answer, %{"end" => {:error, :error, :undef, _stacktrace}}] =
               run_calls(tmp_dir, calls, [end_per_group: 2, end_per_suite: 1], functions_js)

      assert group_answer == %{}
    end

    test "start with an empty process dictionary, no tables and no global names", %{
      tmp_dir: tmp_dir
    } do
      functions_js = """
      init_per_group: (_name, _config) => Type.list([Type.tuple([Type.atom("init"), useState()])]),
      end_per_group: (_name, config) => Type.tuple([Type.atom("fail"), Type.tuple([config, useState()])]),
      my_case: (config) => Type.list([...Type.listToArray(config), Type.tuple([Type.atom("case"), useState()])]),
      """

      # Returns how much is in the process dictionary and how many tables and global names there are,
      # and adds to each.
      helpers_js = """
      const useState = () => {
        const state = Type.tuple([
          Type.integer(ERTS.processDictionary.entries().length),
          Type.integer(ERTS.etsTables.all().length),
          Type.integer(ERTS.globalNames.names().length),
        ]);

        ERTS.processDictionary.put(Type.atom("my_key"), Type.integer(1));
        ERTS.globalNames.register(Type.atom("my_name"), ERTS.INIT_PID);

        ERTS.etsTables.create({
          heir: null,
          isNamed: true,
          keypos: 1,
          name: Type.atom("my_table"),
          protection: "protected",
          type: "set",
        });

        return state;
      };
      """

      calls = [["openScope", "my_group"], ["runCase", "my_case"], ["closeScope", "my_group"]]

      for scheduler_js <- @page_modes do
        assert run_calls(
                 tmp_dir,
                 calls,
                 [init_per_group: 2, end_per_group: 2],
                 functions_js,
                 helpers_js: scheduler_js <> helpers_js
               ) == [
                 %{},
                 %{"case" => {:ok, [init: {0, 0, 0}, case: {0, 0, 0}]}},
                 %{"end" => {:ok, {:fail, {[init: {0, 0, 0}], {0, 0, 0}}}}}
               ]
      end
    end
  end

  describe "runCase()" do
    test "calls the case with the given arg when there are no callbacks", %{tmp_dir: tmp_dir} do
      assert run_cases(tmp_dir, [:my_case], [], "my_case: (arg) => arg") == [
               %{"case" => {:ok, [my_arg: 1]}}
             ]
    end

    test "gives the config init_per_testcase returned to the case and to end_per_testcase",
         %{tmp_dir: tmp_dir} do
      functions_js = """
      init_per_testcase: (name, config) => Type.list([Type.tuple([name, config])]),
      end_per_testcase: (name, config) => Type.tuple([Type.atom("fail"), Type.list([name, config])]),
      my_case: (config) => config,
      """

      callbacks = [init_per_testcase: 2, end_per_testcase: 2]
      config = [my_case: [my_arg: 1]]

      assert run_cases(tmp_dir, [:my_case], callbacks, functions_js) == [
               %{"case" => {:ok, config}, "end" => {:ok, {:fail, [:my_case, config]}}}
             ]
    end

    test "runs neither the case nor end_per_testcase when init_per_testcase gives no config",
         %{tmp_dir: tmp_dir} do
      functions_js = """
      init_per_testcase: (name, _config) => {
        if (name === Type.atom("no_term")) return undefined;
        if (name === Type.atom("improper")) return Type.improperList([Type.tuple([]), Type.tuple([])]);
        return name;
      },
      end_per_testcase: (name, _config) => Type.tuple([Type.atom("fail"), name]),
      no_term: (_config) => Type.atom("ran"),
      improper: (_config) => Type.atom("ran"),
      no_list: (_config) => Type.atom("ran"),
      """

      callbacks = [init_per_testcase: 2, end_per_testcase: 2]

      assert run_cases(tmp_dir, [:no_term, :improper, :no_list], callbacks, functions_js) == [
               %{"init" => {:crash, "Error: not a term: undefined"}},
               %{"init" => {:ok, [{} | {}]}},
               %{"init" => {:ok, :no_list}}
             ]
    end

    test "doesn't run the case when init_per_testcase passes on a bare atom from init_per_group",
         %{tmp_dir: tmp_dir} do
      functions_js = """
      init_per_group: (_name, _config) => Type.list([Type.atom("my_atom")]),
      init_per_testcase: (_name, config) => config,
      my_case: (_config) => Type.atom("ran"),
      """

      calls = [["openScope", "my_group"], ["runCase", "my_case"]]
      callbacks = [init_per_group: 2, init_per_testcase: 2]

      assert run_calls(tmp_dir, calls, callbacks, functions_js) == [
               %{},
               %{"init" => {:ok, [:my_atom]}}
             ]
    end

    test "reports an end_per_testcase that returns a value that isn't a term", %{tmp_dir: tmp_dir} do
      functions_js = """
      end_per_testcase: (name, _config) =>
        name === Type.atom("no_term") ? undefined : Type.tuple([undefined, name]),
      no_term: (_config) => Type.atom("ran"),
      in_tuple: (_config) => Type.atom("ran"),
      """

      answer = %{"case" => {:ok, :ran}, "end" => {:crash, "Error: not a term: undefined"}}

      assert run_cases(tmp_dir, [:no_term, :in_tuple], [end_per_testcase: 2], functions_js) ==
               [answer, answer]
    end

    test "reports only {fail, _} among the pairs end_per_testcase returns", %{tmp_dir: tmp_dir} do
      functions_js = """
      end_per_testcase: (name, _config) => Type.tuple([name, Type.atom("my_reason")]),
      EXIT: (_config) => Type.atom("ran"),
      fail: (_config) => Type.atom("ran"),
      failed: (_config) => Type.atom("ran"),
      """

      names = ["EXIT", "fail", "failed"]

      assert run_cases(tmp_dir, names, [end_per_testcase: 2], functions_js) == [
               %{"case" => {:ok, :ran}},
               %{"case" => {:ok, :ran}, "end" => {:ok, {:fail, :my_reason}}},
               %{"case" => {:ok, :ran}}
             ]
    end

    test "reports a callback that is missing on the page", %{tmp_dir: tmp_dir} do
      functions_js = """
      my_case: (_config) => Type.atom("ran"),
      """

      assert [%{"init" => {:error, :error, :undef, _init_stacktrace}} = answer] =
               run_cases(tmp_dir, [:my_case], [init_per_testcase: 2], functions_js)

      assert Map.keys(answer) == ["init"]

      assert [%{"case" => {:ok, :ran}, "end" => {:error, :error, :undef, _end_stacktrace}}] =
               run_cases(tmp_dir, [:my_case], [end_per_testcase: 2], functions_js)
    end

    test "keeps the process dictionary, the tables and the global names from init_per_testcase to end_per_testcase, and drops them before the next case",
         %{tmp_dir: tmp_dir} do
      # Each step returns or puts in the config whether the state was there before it. One of the
      # tables has the root process as its heir.
      functions_js = """
      init_per_testcase: (_name, _config) => {
        const before = state();

        ERTS.processDictionary.put(Type.atom("my_key"), Type.integer(1));
        ERTS.globalNames.register(Type.atom("my_name"), ERTS.INIT_PID);
        createTable("my_table", null);
        createTable("my_inherited_table", {pid: ERTS.INIT_PID, data: Type.atom("my_data")});

        return Type.list([Type.tuple([Type.atom("init"), before])]);
      },
      end_per_testcase: (_name, _config) => Type.tuple([Type.atom("fail"), state()]),
      my_case: (config) => Type.list([...Type.listToArray(config), Type.tuple([Type.atom("case"), state()])]),
      """

      helpers_js = """
      const createTable = (name, heir) =>
        ERTS.etsTables.create({
          heir,
          isNamed: true,
          keypos: 1,
          name: Type.atom(name),
          protection: "protected",
          type: "set",
        });

      const state = () =>
        Type.tuple([
          Type.integer(ERTS.processDictionary.entries().length),
          Type.integer(ERTS.etsTables.all().length),
          Type.integer(ERTS.globalNames.names().length),
        ]);
      """

      callbacks = [init_per_testcase: 2, end_per_testcase: 2]

      answer = %{
        "case" => {:ok, [init: {0, 0, 0}, case: {1, 2, 1}]},
        "end" => {:ok, {:fail, {1, 2, 1}}}
      }

      for scheduler_js <- @page_modes do
        assert run_cases(
                 tmp_dir,
                 [:my_case, :my_case],
                 callbacks,
                 functions_js,
                 scheduler_js <> helpers_js
               ) == [answer, answer]
      end
    end

    test "reports what running the on_exit callbacks of an ExUnit test gave, unless it's :ok",
         %{tmp_dir: tmp_dir} do
      # The handler's answer depends on the test that ran last.
      helpers_js = """
      #{ex_unit_js()}

      const map = (object) =>
        Type.map(Object.entries(object).map(([key, value]) => [Type.atom(key), value]));

      const define = (name, arity, fun) =>
        Interpreter.defineErlangFunction("stdlib_page_test_suite", name, arity, fun);

      const names = ["passes", "fails", "raises", "in_setup"];
      const tests = names.map((name) => map({name: Type.atom(name), tags: map({})}));
      let current = null;

      define("__ex_unit__", 0, () => map({tests: Type.list(tests)}));
      define("__ex_unit__", 1, () => map({"async?": Type.boolean(false), group: Type.nil()}));

      define("__ex_unit__", 2, (_kind, context) => {
        current = Type.atomToString(Type.mapGet(context, Type.atom("test")));
        return current === "in_setup" ? Type.atom("no_context") : context;
      });

      for (const name of names) {
        define(name, 1, () => Type.atom("ran"));
      }

      Interpreter.defineErlangFunction("Elixir.ExUnit.OnExitHandler", "run", 2, (_pid, timeout) => {
        if (current === "passes") return Type.atom("ok");
        if (current === "raises") Interpreter.raiseArgumentError("my message");
        return Type.tuple([Type.atom("exit"), timeout, Type.list()]);
      });
      """

      calls = for name <- ["passes", "fails", "raises", "in_setup"], do: ["runCase", name]

      assert [
               %{"case" => {:ok, :ran}} = passed,
               %{"case" => {:ok, :ran}, "end" => {:ok, {:exit, :infinity, []}}},
               %{"case" => {:ok, :ran}, "end" => {:error, :error, %ArgumentError{}, _stacktrace}},
               %{"init" => {:ok, :no_context}} = failed_setup
             ] =
               run_calls(tmp_dir, calls, [], "",
                 helpers_js: helpers_js,
                 run_js: ~s'{configs: [Type.map()], kind: "elixir", scopeEnv: new Map()}'
               )

      assert Map.keys(passed) == ["case"]
      assert Map.keys(failed_setup) == ["init"]

      # With pausable execution off there are no on_exit callbacks, so the handler isn't called.
      assert run_calls(tmp_dir, [["runCase", "raises"], ["runCase", "in_setup"]], [], "",
               helpers_js: "ERTS.scheduler = null;" <> helpers_js,
               run_js: ~s'{configs: [Type.map()], kind: "elixir", scopeEnv: new Map()}'
             ) == [%{"case" => {:ok, :ran}}, %{"init" => {:ok, :no_context}}]
    end

    test "gives an ExUnit test the stacktrace depth and the caller of ExUnit's runner, and a Common Test case neither",
         %{tmp_dir: tmp_dir} do
      # The case gives the depth and its current stacktrace, without an entry of its own, and changes the
      # depth, which the case after it doesn't find.
      functions_js = """
      __ex_unit__: () => Type.map([[Type.atom("tests"), Type.list([test])]]),
      my_case: (_config) => {
        const {callStack} = ERTS;
        const depth = Type.integer(callStack.backtraceDepth);
        const stacktrace = callStack.boxFrames(callStack.snapshot());
        callStack.backtraceDepth = 3;

        return Type.tuple([depth, stacktrace]);
      },
      """

      helpers_js = """
      #{ex_unit_js()}

      const test = Type.map([
        [Type.atom("name"), Type.atom("my_case")],
        [Type.atom("tags"), Type.map()],
      ]);

      Interpreter.defineErlangFunction("stdlib_page_test_suite", "__ex_unit__", 1, () =>
        Type.map([
          [Type.atom("async?"), Type.boolean(false)],
          [Type.atom("group"), Type.nil()],
        ]));

      Interpreter.defineErlangFunction("stdlib_page_test_suite", "__ex_unit__", 2, (_kind, context) => context);
      """

      calls = [["runCase", "my_case"], ["runCase", "my_case"]]

      for scheduler_js <- @page_modes,
          {run_js, expected} <- [
            {~s'{configs: [Type.map()], kind: "elixir", scopeEnv: new Map()}',
             {20, [{ExUnit.Runner, :exec_test, 2, []}]}},
            {~s'{kind: "otp"}', {8, []}}
          ] do
        answers =
          run_calls(tmp_dir, calls, [], functions_js,
            helpers_js: scheduler_js <> helpers_js,
            run_js: run_js
          )

        assert answers == [%{"case" => {:ok, expected}}, %{"case" => {:ok, expected}}]
      end
    end

    test "gives an ExUnit test the path of an empty folder for its tmp_dir tag", %{
      tmp_dir: tmp_dir
    } do
      # The functions of an ExUnit module that the page calls, for tests that differ only in the tag. Each
      # test gives the path and what is in the folder of the app's files, and then writes to its own folder.
      helpers_js = """
      #{opfs_js()}
      #{ex_unit_js()}

      const module = "stdlib_page_test_suite";
      const tags = {
        absent: [],
        "my name: <1>": Type.boolean(true),
        my_path: Type.bitstring("a/b"),
        my_path_with_dots: Type.bitstring("a/./c/../b/."),
        my_path_with_slash: Type.bitstring("a/b/"),
        off: Type.boolean(false),
      };

      const define = (name, arity, fun) =>
        Interpreter.defineErlangFunction(module, name, arity, fun);

      const map = (object) =>
        Type.map(Object.entries(object).map(([key, value]) => [Type.atom(key), value]));

      const tests = Object.entries(tags).map(([name, tag]) =>
        map({name: Type.atom(name), tags: map(name === "absent" ? {} : {tmp_dir: tag})}));

      define("__ex_unit__", 0, () => map({tests: Type.list(tests)}));
      define("__ex_unit__", 1, () => map({"async?": Type.boolean(false), group: Type.nil()}));
      define("__ex_unit__", 2, (_kind, context) => context);

      for (const name of Object.keys(tags)) {
        Interpreter.defineWaitingPort(module, name, 1, async (context) => {
          const key = Type.atom("tmp_dir");

          if (!Type.mapHas(context, key)) {
            return Type.nil();
          }

          const path = Type.mapGet(context, key);
          const before = paths();

          if (Type.isBinary(path)) {
            await ERTS.fileSystem.makeDirectory(`${Bitstring.toText(path)}/my_dir`);
            await ERTS.fileSystem.writeFile(`${Bitstring.toText(path)}/my_dir/my_file`, new Uint8Array(1));
          }

          return Type.tuple([path, Type.bitstring(before)]);
        });
      }
      """

      calls =
        for name <- [
              "absent",
              "off",
              "my name: <1>",
              "my name: <1>",
              "my_path",
              "my_path_with_dots",
              "my_path_with_slash"
            ],
            do: ["runCase", name]

      answers =
        run_calls(tmp_dir, calls, [], "",
          helpers_js: helpers_js,
          run_js: ~s'{configs: [Type.map()], kind: "elixir", scopeEnv: new Map()}'
        )

      dir = "tmp/stdlib_page_test_suite"
      named = {"/$hologram/files/#{dir}/my-name---1-", "tmp/ #{dir}/ #{dir}/my-name---1-/"}

      assert [
               nil,
               {false, ""},
               ^named,
               ^named,
               {path, paths},
               {path_with_dots, _paths_with_dots},
               {path_with_slash, _paths_with_slash}
             ] =
               for(%{"case" => {:ok, result}} <- answers, do: result)

      assert path == "/$hologram/files/#{dir}/my_path/a/b"
      assert String.ends_with?(paths, "#{dir}/my_path/ #{dir}/my_path/a/ #{dir}/my_path/a/b/")

      assert path_with_dots == "/$hologram/files/#{dir}/my_path_with_dots/a/b"
      assert path_with_slash == "/$hologram/files/#{dir}/my_path_with_slash/a/b"
    end
  end

  defp beam_dir(tmp_dir), do: Path.join(tmp_dir, "beams")

  # Returns the names and the sources of the page's scripts, in the order it loads them. Checks that
  # the page sets up the list the scripts announce themselves in before it loads them.
  defp build_and_read_scripts(suite, tmp_dir) do
    static_dir = Path.join(tmp_dir, "static")
    page = build!(suite, static_dir)

    html =
      static_dir
      |> Path.join(page)
      |> File.read!()

    [before_scripts | _rest] = String.split(html, "<script src=", parts: 2)
    assert before_scripts =~ "<script>globalThis.Hologram = {pendingScripts: []};</script>"

    for [file_name, name] <-
          Regex.scan(~r'<script src="/((\w+)-\w+\.js)"></script>', html, capture: :all_but_first) do
      js =
        static_dir
        |> Path.join(file_name)
        |> File.read!()

      {name, js}
    end
  end

  defp callback_mfas(suite),
    do: for({name, arity} <- suite.callbacks, do: {:fixture_SUITE, name, arity})

  defp case_mfas(suite),
    do: for(suite_case <- suite.cases, do: {suite_case.module, suite_case.name, 1})

  # Compiles a suite with one case that has the given body.
  defp compile_case!(body, tmp_dir) do
    path = Path.join(tmp_dir, "fixture_SUITE.erl")

    File.write!(path, """
    -module(fixture_SUITE).
    -export([all/0, my_case/1]).
    all() -> [my_case].
    my_case(_Config) -> #{body}.
    """)

    suite = StdlibSuite.compile_otp!(path, beam_dir(tmp_dir))
    on_exit(fn -> StdlibSuite.unload(suite) end)

    suite
  end

  # A function that can pause is defined with a function of its own.
  defp defined_from_bytecode?(js, module, name, arity) do
    Enum.any?(
      ["defineErlangFunction", "definePausableFunction"],
      &defined_in_minified?(js, &1, module, name, arity)
    )
  end

  # Defines the functions the page calls around an ExUnit test, which do nothing.
  defp ex_unit_js do
    """
    Interpreter.defineErlangFunction("rand", "seed", 2, () => Type.nil());
    Interpreter.defineErlangFunction("gen_server", "start", 4, () => Type.atom("ok"));
    Interpreter.defineErlangFunction("Elixir.ExUnit.OnExitHandler", "register", 1, () => Type.atom("ok"));
    Interpreter.defineErlangFunction("Elixir.ExUnit.OnExitHandler", "run", 2, () => Type.atom("ok"));
    """
  end

  # Puts OPFS in place, and defines paths(), which gives what is in the directory of the app's files.
  defp opfs_js do
    opfs_url = BytecodeRunner.import_url("test/javascript/support/opfs.mjs")

    """
    const {installOpfs} = await import("#{opfs_url}");
    const opfs = installOpfs();

    const pathsIn = (entries, prefix) =>
      [...entries].flatMap(([name, entry]) =>
        entry instanceof Map
          ? [`${prefix}${name}/`, ...pathsIn(entry, `${prefix}${name}/`)]
          : [`${prefix}${name}`]);

    const paths = () =>
      pathsIn(opfs.files.get("hologram_files") ?? new Map(), "").sort().join(" ");
    """
  end

  # Calls the page's functions one after another, each given as [function, name], with the config
  # [my_arg: 1] to start with, and returns the decoded steps of their answers. The suite's functions
  # are the entries of a JS object. The options are JS too: code to run before the functions are defined,
  # and an object with more of the run's state.
  defp run_calls(tmp_dir, calls, callbacks, functions_js, opts \\ []) do
    source = """
    -module(stdlib_page_test_identity).
    -export([id/1]).
    id(X) -> X.
    """

    page_url = BytecodeRunner.import_url("test/javascript/support/stdlib_page.mjs")
    callbacks_js = Jason.encode!(for {name, arity} <- callbacks, do: "#{name}/#{arity}")

    setup_js = """
    const page = await import("#{page_url}");

    #{opts[:helpers_js]}

    for (const [name, fun] of Object.entries({#{functions_js}})) {
      Interpreter.defineErlangFunction("stdlib_page_test_suite", name, fun.length, fun);
    }

    const arg = Type.list([Type.tuple([Type.atom("my_arg"), Type.integer(1)])]);
    const run = {callbacks: #{callbacks_js}, configs: [arg], kind: "otp", ...#{opts[:run_js] || "{}"}};
    const answers = [];

    for (const [functionName, name] of #{Jason.encode!(calls)}) {
      answers.push(await page[functionName](run, "stdlib_page_test_suite", name));
    }
    """

    answers_js = "Type.list(answers.map((answer) => Type.bitstring(answer)))"

    assert [{:ok, answers}] =
             source
             |> BytecodeRunner.compile_erlang()
             |> BytecodeRunner.run_js([{:id, [{:js, answers_js}]}], tmp_dir, setup_js: setup_js)

    for answer <- answers do
      answer
      |> Jason.decode!()
      |> Map.new(fn {step, result} -> {step, BytecodeRunner.decode_js_result(result)} end)
    end
  end

  defp run_cases(
         tmp_dir,
         names,
         callbacks,
         functions_js,
         helpers_js \\ ""
       ) do
    calls = Enum.map(names, &["runCase", &1])
    run_calls(tmp_dir, calls, callbacks, functions_js, helpers_js: helpers_js)
  end
end
