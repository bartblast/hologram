defmodule Hologram.Test.StdlibPage do
  @moduledoc false

  # Builds an HTML page that can run the cases of a compiled suite (see Hologram.Test.StdlibSuite),
  # with the pipeline that builds the pages of an app, so the suites test the code that ships.
  # The exceptions are the few functions that stdlib_page.mjs replaces, listed in its top comment.

  alias Hologram.Commons.PLT
  alias Hologram.Compiler
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.Esbuild
  alias Hologram.Compiler.JsCode
  alias Hologram.Compiler.PausableFunctions
  alias Hologram.Compiler.UnicodeLiterals
  alias Hologram.Reflection
  alias Hologram.Test.Helpers
  alias Hologram.Test.StdlibSuite

  @root Path.expand("../../..", __DIR__)
  @js_dir Path.join(@root, "assets/js")
  # The runtime entry the cases hang on, since the walk of the call graph starts from the runtime's
  # entries.
  @case_entry {:maps, :get, 2}

  # What the page itself calls around each ExUnit test, to seed the random numbers, set test_pid, start
  # ExUnit's servers and run the on_exit callbacks, with the functions these call by a name known only at
  # run time.
  @ex_unit_mfas [
    {:erlang, :phash2, 1},
    {:erlang, :self, 0},
    {:gen_server, :start, 4},
    {:rand, :seed, 2},
    {ExUnit.CaptureServer, :handle_call, 3},
    {ExUnit.CaptureServer, :handle_cast, 2},
    {ExUnit.CaptureServer, :handle_info, 2},
    {ExUnit.CaptureServer, :init, 1},
    {ExUnit.OnExitHandler, :on_exit_runner_loop, 0},
    {ExUnit.OnExitHandler, :register, 1},
    {ExUnit.OnExitHandler, :run, 2},
    {ExUnit.Server, :handle_call, 3},
    {ExUnit.Server, :handle_cast, 2},
    {ExUnit.Server, :handle_info, 2},
    {ExUnit.Server, :init, 1}
  ]

  @page_js_path Path.join(@root, "test/javascript/support/stdlib_page.mjs")

  # In the client's folder for the app's files, the only one it can write to.
  @priv_dir "/$hologram/files/priv_dir"

  @doc """
  Builds the page into the given dir and returns its file name. The page has these functions, which
  take names as strings and return a promise of the results as JSON (see stdlib_page.mjs):

    * `openScope(module, group)` - calls the init callback of the group, or of the suite when the
      group is null. The groups and cases run until the scope is closed get the config it returns.
      For an ExUnit module it calls the setup_all callbacks, which return the context. The group is
      the position of the parameter set to run them with, from 1, or null when the module has none
    * `runCase(module, name)` - runs a case with the case callbacks around it, or an ExUnit test
      between its setup and on_exit callbacks
    * `closeScope(module, group)` - calls the end callback of the scope opened last, if it has one

  Each call of these functions runs its callbacks, and the case, in one new process, except for the
  on_exit callbacks, which run once that process has ended. With pausable execution off the page has no
  processes, so they run in the root process, and there are no on_exit callbacks.
  """
  @spec build!(StdlibSuite.t(), Path.t()) :: String.t()
  def build!(suite, static_dir) do
    tmp_dir = Path.join(static_dir, "tmp")
    File.mkdir_p!(tmp_dir)

    {:ok, sup} = DynamicSupervisor.start_link(strategy: :one_for_one)

    {functions_js, own_scripts, runner_js} =
      try do
        build_scripts(suite, sup)
      after
        DynamicSupervisor.stop(sup)
      end

    # The runner's script comes last, since starting the runtime defines the scripts that have announced
    # themselves by then.
    scripts = List.flatten([{"functions", functions_js}, own_scripts, {"runner", runner_js}])

    entry_files_info =
      for {name, js} <- scripts do
        path = Path.join(tmp_dir, "#{name}.entry.js")
        File.write!(path, js)

        {nil, path, name}
      end

    script_tags =
      entry_files_info
      |> Compiler.bundle(
        esbuild_bin_path: Esbuild.bin_path(Reflection.esbuild_dir()),
        js_dir: @js_dir,
        static_dir: static_dir,
        tmp_dir: tmp_dir
      )
      |> Enum.map_join(
        "\n",
        &~s'<script src="/#{Path.basename(&1.static_bundle_path)}"></script>'
      )

    static_dir
    |> Path.join("index.html")
    |> File.write!("""
    <!DOCTYPE html>
    <meta charset="utf-8">
    <script>globalThis.Hologram = {pendingScripts: []};</script>
    #{script_tags}
    """)

    "index.html"
  end

  # Returns the script with the functions the cases reach, the regex scripts and the code table's script
  # when they need them, by name, and the script that starts the runtime. The first script is built
  # like an app's page, with every module in it compiled from its BEAM file, the suite's own ones
  # included.
  defp build_scripts(suite, sup) do
    suite_modules = Enum.filter(suite.modules, &Reflection.alias?/1)
    module_info_plt = build_module_info_plt(suite, suite_modules, sup)
    erlang_info_plt = PLT.start(supervisor: sup)
    ir_plt = PLT.start(supervisor: sup)

    call_graph =
      CallGraph.start(
        erlang_info_plt: erlang_info_plt,
        erlang_js_dir: Path.join(@js_dir, "erlang"),
        module_info_plt: module_info_plt,
        supervisor: sup
      )

    # A case is listed once per group it's in, or once per parameter set.
    case_edges =
      suite.cases
      |> Enum.map(&{@case_entry, {&1.module, &1.name, 1}})
      |> Enum.uniq()

    callback_edges =
      for module <- suite.modules,
          {name, arity} <- suite.callbacks,
          do: {@case_entry, {module, name, arity}}

    # What the page builds the contexts from and runs the setup callbacks with. Only the modules of an
    # ExUnit suite have them.
    ex_unit_edges =
      for module <- suite.modules,
          {:__ex_unit__, arity} <- module.module_info(:exports),
          do: {@case_entry, {module, :__ex_unit__, arity}}

    page_edges =
      if suite.kind == :elixir, do: Enum.map(@ex_unit_mfas, &{@case_entry, &1}), else: []

    called_edges =
      for module <- suite.called,
          {name, arity} <- module.module_info(:exports),
          do: {@case_entry, {module, name, arity}}

    call_graph
    |> CallGraph.add_edges(
      case_edges ++ callback_edges ++ ex_unit_edges ++ page_edges ++ called_edges
    )
    |> CallGraph.add_non_discoverable_edges()

    Compiler.build_reach!(call_graph, ir_plt)

    pausable_mfas =
      if Hologram.pausable_execution?(),
        do: PausableFunctions.list(erlang_info_plt),
        else: MapSet.new()

    mfa_sets = %{
      pausable_mfas: pausable_mfas,
      server_only_mfas: CallGraph.server_only_mfas(call_graph)
    }

    pattern_makers = CallGraph.list_pattern_makers(call_graph)

    CallGraph.remove_manually_ported_mfas(call_graph)
    app_versions = Compiler.build_app_versions(call_graph)
    %{mfas: mfas} = CallGraph.runtime_analysis(call_graph)

    # With the whole Unicode data, which covers whatever the suite's regexes use.
    regex_scripts =
      mfas
      |> Compiler.list_regex_scripts(pattern_makers)
      |> then(&if(&1 == [], do: [], else: Enum.concat(&1, [:regex_unicode])))
      |> Enum.map(&{to_string(&1), regex_script_js(&1)})

    code_scripts =
      mfas
      |> Compiler.list_code_scripts()
      |> Enum.map(fn
        :code_loader -> {"code_loader", Compiler.build_code_loader_js(@js_dir)}
        :code_table -> {"code_table", Compiler.build_code_table_js(@js_dir)}
      end)

    ir_modules = Compiler.list_ir_modules(mfas, module_info_plt)
    Compiler.build_missing_ir!(ir_plt, ir_modules)

    functions_js =
      Compiler.build_page_js(mfas, ir_plt, mfa_sets,
        erlang_info_plt: erlang_info_plt,
        js_dir: @js_dir,
        module_info_plt: module_info_plt
      )

    clause_heads_js = Compiler.render_manually_ported_clause_heads(ir_plt, [])

    runner_js = runner_js(suite, clause_heads_js, app_versions)

    {functions_js, code_scripts ++ regex_scripts, runner_js}
  end

  defp build_module_info_plt(suite, suite_modules, sup) do
    plt =
      [supervisor: sup]
      |> PLT.start()
      |> Compiler.build_module_info_plt!(nil, supervisor: sup)

    for module <- suite_modules do
      beam_info =
        suite.beam_dir
        |> Path.join("#{module}.beam")
        |> String.to_charlist()
        |> Reflection.beam_info()

      PLT.put(plt, module, beam_info)
    end

    # The page reaches what the runtime's entries lead to, and no page of the project.
    Helpers.keep_walk_entries(plt, [])
  end

  defp regex_script_js(:regex_compiler), do: Compiler.build_regex_compiler_js(@js_dir)
  defp regex_script_js(:regex_engine), do: Compiler.build_regex_engine_js(@js_dir)
  defp regex_script_js(:regex_unicode), do: Compiler.build_regex_unicode_js(@js_dir)

  # The config has stacktraces on, since the BEAM always has them and OTP suites match on them.
  defp runner_js(suite, definitions_js, app_versions) do
    callbacks = Enum.map(suite.callbacks, fn {name, arity} -> "#{name}/#{arity}" end)

    start_opts = %{
      config: %{stacktraces: true},
      consolidatedProtocols: suite.consolidated_protocols,
      pausableExecution: Hologram.pausable_execution?(),
      pcre2Version: :re.version()
    }

    # The page holds all the functions, so there is no error bundle to define its ports.
    ported_functions =
      Compiler.render_ported_functions(
        Compiler.list_runtime_ported_mfas([]) ++ CallGraph.error_manually_ported_elixir_mfas(),
        @js_dir
      )

    """
    import {closeScope, deps, openScope, runCase, start} from #{Jason.encode!(@page_js_path)};
    #{ported_functions.import_statements}

    const {
      Bitstring,
      ERTS,
      ElementRefRegistry,
      HologramBoxedError,
      HologramInterpreterError,
      Interpreter,
      MemoryStorage,
      Type,
      Utils,
    } = deps;

    ERTS.appVersions = #{JsCode.encode_app_versions(app_versions)};
    ERTS.unicodeLiterals = #{UnicodeLiterals.js()};

    start(#{Jason.encode!(start_opts)}, #{ported_functions.entries});

    #{definitions_js}

    const run = {
      callbacks: #{Jason.encode!(callbacks)},
      configs: #{initial_configs_js(suite.kind)},
      kind: #{Jason.encode!(suite.kind)},
      privDir: #{Jason.encode!(@priv_dir)},
    };

    globalThis.closeScope = (module, group) => closeScope(run, module, group);
    globalThis.openScope = (module, group) => openScope(run, module, group);
    globalThis.runCase = (module, name) => runCase(run, module, name);
    """
  end

  # A Common Test suite starts with the config's data_dir and priv_dir. The page has no files of the
  # suite, so the data_dir only gives a suite a path to build others from, for compile:file/1 (see
  # stdlib_page.mjs). The priv_dir is a folder for the files the cases write, which the page makes when
  # the suite's scope is opened. An ExUnit module's context is built when its scope is opened.
  defp initial_configs_js(:elixir), do: "[]"

  defp initial_configs_js(:otp) do
    dirs_js =
      Enum.map_join([data_dir: "/data/", priv_dir: @priv_dir <> "/"], ", ", fn {key, path} ->
        ~s'[Type.atom("#{key}"), Type.charlist("#{path}")]'
      end)

    "[Type.keywordList([#{dirs_js}])]"
  end
end
