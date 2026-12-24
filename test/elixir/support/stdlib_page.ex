defmodule Hologram.Test.StdlibPage do
  @moduledoc false

  # Builds an HTML page that can run the cases of a compiled suite (see Hologram.Test.StdlibSuite),
  # with the pipeline that builds the pages of an app, so the suites test the code that ships.
  # The exceptions are application:start/1, erts_debug:get_internal_state/1 and
  # erts_debug:set_internal_state/2, which stdlib_page.mjs replaces.

  alias Hologram.Commons.PLT
  alias Hologram.Compiler
  alias Hologram.Compiler.Bytecode
  alias Hologram.Compiler.CallGraph
  alias Hologram.Compiler.CompiledErlang
  alias Hologram.Compiler.Esbuild
  alias Hologram.Compiler.UnicodeLiterals
  alias Hologram.Reflection
  alias Hologram.Test.BytecodeRunner
  alias Hologram.Test.StdlibSuite

  @root Path.expand("../../..", __DIR__)
  @js_dir Path.join(@root, "assets/js")
  # The runtime entry the cases hang on, since the walk of the call graph starts from the runtime's
  # entries. A hand-ported Erlang function, because such a function never counts as async, while any
  # other entry would become async, with its callers, when a case reaches Task.await/1.
  @case_entry {:maps, :get, 2}

  @page_js_path Path.join(@root, "test/javascript/support/stdlib_page.mjs")

  @doc """
  Builds the page into the given dir and returns its file name. The page has these functions, which
  take names as strings and return a promise of the results as JSON (see stdlib_page.mjs):

    * `openScope(module, group)` - calls the init callback of the group, or of the suite when the
      group is null. The groups and cases run until the scope is closed get the config it returns
    * `runCase(module, name)` - runs a case with the case callbacks around it
    * `closeScope(module, group)` - calls the end callback of the scope opened last
  """
  @spec build!(StdlibSuite.t(), Path.t()) :: String.t()
  def build!(suite, static_dir) do
    tmp_dir = Path.join(static_dir, "tmp")
    File.mkdir_p!(tmp_dir)

    {:ok, sup} = DynamicSupervisor.start_link(strategy: :one_for_one)

    {functions_js, regex_scripts, runner_js} =
      try do
        build_scripts(suite, sup)
      after
        DynamicSupervisor.stop(sup)
      end

    # The regex scripts come before the runner's, since starting the runtime defines the scripts that
    # have announced themselves by then.
    scripts = List.flatten([{"functions", functions_js}, regex_scripts, {"runner", runner_js}])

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

  # Returns the script with the functions the cases reach, the regex scripts they need, by name, and
  # the script that starts the runtime and holds the suite's own Elixir modules. Those are compiled
  # from bytecode here, as their BEAM files aren't on the code path. The first script is built like an
  # app's page, so the standard library in it is compiled from bytecode and other Elixir modules, like
  # ExUnit's, are rendered from IR.
  defp build_scripts(suite, sup) do
    suite_modules = Enum.filter(suite.modules, &Reflection.alias?/1)
    module_info_plt = build_module_info_plt(suite, suite_modules, sup)
    erlang_info_plt = PLT.start(supervisor: sup)
    ir_plt = PLT.start(supervisor: sup)

    call_graph =
      CallGraph.start(
        beam_elixir_modules: MapSet.new(suite_modules ++ Hologram.bytecode_elixir_modules()),
        erlang_info_plt: erlang_info_plt,
        erlang_js_dir: Path.join(@js_dir, "erlang"),
        module_info_plt: module_info_plt,
        supervisor: sup
      )

    # A case is listed once per group it's in.
    case_edges =
      suite.cases
      |> Enum.map(&{@case_entry, {&1.module, &1.name, 1}})
      |> Enum.uniq()

    callback_edges =
      for module <- suite.modules,
          {name, arity} <- suite.callbacks,
          do: {@case_entry, {module, name, arity}}

    called_edges =
      for module <- suite.called,
          {name, arity} <- module.module_info(:exports),
          do: {@case_entry, {module, name, arity}}

    call_graph
    |> CallGraph.add_edges(case_edges ++ callback_edges ++ called_edges)
    |> CallGraph.add_non_discoverable_edges()

    no_diff = %{added_modules: [], edited_modules: [], removed_modules: []}
    Compiler.build_reach!(call_graph, ir_plt, no_diff)

    # Listed before the manually ported MFAs are removed, as in the compile task.
    async_mfas = CallGraph.list_async_mfas(call_graph)
    copy_mfas = CallGraph.list_async_copy_mfas(call_graph, async_mfas)
    mfa_sets = %{async_mfas: async_mfas, copy_mfas: copy_mfas, pausable_mfas: MapSet.new()}
    pattern_makers = CallGraph.list_pattern_makers(call_graph)

    CallGraph.remove_manually_ported_mfas(call_graph)
    app_versions = Compiler.build_app_versions(call_graph)
    %{mfas: mfas} = CallGraph.runtime_analysis(call_graph)

    regex_scripts =
      mfas
      |> Compiler.list_regex_scripts(pattern_makers)
      |> Enum.map(&{to_string(&1), regex_script_js(&1)})

    {suite_mfas, other_mfas} =
      Enum.split_with(mfas, fn {module, _name, _arity} -> module in suite_modules end)

    ir_modules = Compiler.list_ir_modules(other_mfas, module_info_plt)
    Compiler.build_missing_ir!(ir_plt, ir_modules)

    functions_js =
      Compiler.build_page_js(other_mfas, ir_plt, PLT.start(supervisor: sup), mfa_sets,
        erlang_info_plt: erlang_info_plt,
        js_dir: @js_dir,
        module_info_plt: module_info_plt
      )

    suite_js =
      suite_mfas
      |> Enum.group_by(&elem(&1, 0), fn {_module, name, arity} -> {name, arity} end)
      |> Enum.map(fn {module, functions} ->
        compile_module(PLT.get!(erlang_info_plt, module), functions, mfa_sets)
      end)
      |> BytecodeRunner.with_shared_names()

    clause_heads_js = Compiler.render_manually_ported_clause_heads(ir_plt, [])

    runner_js = runner_js(suite, clause_heads_js <> "\n\n" <> suite_js, app_versions)

    {functions_js, regex_scripts, runner_js}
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

    plt
  end

  defp compile_module(info, functions, mfa_sets) do
    info.beam_path
    |> File.read!()
    |> CompiledErlang.beam_file()
    |> Bytecode.compile(Bytecode.families(),
      async_mfas: mfa_sets.async_mfas,
      copy_mfas: mfa_sets.copy_mfas,
      functions: MapSet.new(functions),
      skip: info.skipped
    )
  end

  defp regex_script_js(:regex_compiler), do: Compiler.build_regex_compiler_js(@js_dir)
  defp regex_script_js(:regex_engine), do: Compiler.build_regex_engine_js(@js_dir)

  # The config has stacktraces on, since the BEAM always has them and OTP suites match on them.
  defp runner_js(suite, definitions_js, app_versions) do
    callbacks = Enum.map(suite.callbacks, fn {name, arity} -> "#{name}/#{arity}" end)

    start_opts = %{
      appVersions: Map.new(app_versions),
      config: %{stacktraces: true},
      pcre2Version: :re.version()
    }

    """
    import {closeScope, deps, openScope, runCase, start} from #{Jason.encode!(@page_js_path)};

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

    ERTS.unicodeLiterals = {identifiers:#{UnicodeLiterals.identifiers()}};

    start(#{Jason.encode!(start_opts)});

    #{definitions_js}

    const run = {
      callbacks: #{Jason.encode!(callbacks)},
      configs: [#{case_arg_js(suite.kind)}],
    };

    globalThis.closeScope = (module, group) => closeScope(run, module, group);
    globalThis.openScope = (module, group) => openScope(run, module, group);
    globalThis.runCase = (module, name) => runCase(run, module, name);
    """
  end

  # What a case needs at least: a Common Test config or an ExUnit context.
  defp case_arg_js(:elixir), do: "Type.map([])"
  defp case_arg_js(:otp), do: "Type.list([])"
end
