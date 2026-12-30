alias Hologram.Commons.FileUtils
alias Hologram.Commons.PLT
alias Hologram.Compiler
alias Hologram.Compiler.CallGraph
alias Hologram.Compiler.Esbuild
alias Hologram.Reflection

Benchee.run(
  %{
    "bundle/2" => fn {entry_files_info, opts} ->
      Compiler.bundle(entry_files_info, opts)
    end
  },
  before_scenario: fn _input ->
    tmp_dir = Path.join([Reflection.tmp_dir(), "benchmarks", "compiler", "bundle_2"])

    opts = [
      esbuild_bin_path: Esbuild.install!(Reflection.esbuild_dir()),
      js_dir: Path.join([Reflection.root_dir(), "assets", "js"]),
      tmp_dir: tmp_dir,
      static_dir: Path.join(tmp_dir, "static")
    ]

    FileUtils.recreate_dir(opts[:tmp_dir])
    File.mkdir!(opts[:static_dir])

    ir_plt = Compiler.build_ir_plt()

    page_modules = Reflection.list_pages()
    call_graph = Compiler.build_bundle_call_graph!(ir_plt, page_modules)
    module_info_plt = CallGraph.module_info_plt(call_graph)

    # The entry files are built here, outside the measured region, with the options the compile task
    # gives them.
    entry_file_opts =
      Keyword.merge(opts,
        compiled_erlang_plt: PLT.start(),
        erlang_info_plt: call_graph.erlang_info_plt,
        module_info_plt: module_info_plt,
        module_metadata: Compiler.build_module_metadata(module_info_plt),
        subsystems: [:data_layer, :dev_tools]
      )

    # Must be computed before remove_manually_ported_mfas/1 strips the Task.await/1 vertex.
    async_mfas = CallGraph.list_async_mfas(call_graph)

    mfa_sets = %{
      async_mfas: async_mfas,
      copy_mfas: CallGraph.list_async_copy_mfas(call_graph, async_mfas),
      pausable_mfas: MapSet.new(),
      server_only_mfas: CallGraph.server_only_mfas(call_graph)
    }

    CallGraph.remove_manually_ported_mfas(call_graph)

    runtime_analysis = CallGraph.runtime_analysis(call_graph)

    # Derived before the graph is split into runtime and page parts, so that the
    # applications reached from pages are named as well.
    app_versions = Compiler.build_app_versions(call_graph)

    call_graph_for_pages =
      CallGraph.remove_runtime_mfas!(call_graph, runtime_analysis.shared_mfas)

    runtime_js_binding_modules =
      runtime_analysis.eager_mfas
      |> Compiler.list_js_import_modules(ir_plt, module_info_plt)
      |> MapSet.new()

    error_entry_file_path =
      Compiler.create_error_bundle_entry_file(
        runtime_analysis.error_mfas,
        ir_plt,
        mfa_sets,
        Keyword.put(entry_file_opts, :runtime_js_binding_modules, runtime_js_binding_modules)
      )

    runtime_entry_file_path =
      Compiler.create_runtime_entry_file(
        runtime_analysis.eager_mfas,
        ir_plt,
        mfa_sets,
        app_versions,
        Keyword.put(entry_file_opts, :error_bundle, %{
          js: File.read!(error_entry_file_path),
          mfas: runtime_analysis.error_mfas
        })
      )

    mfas_by_page =
      page_modules
      |> Compiler.list_bundle_reach_by_page(call_graph_for_pages)
      |> Enum.map(fn {page_module, reach} -> {page_module, reach.mfas} end)

    page_entry_files_info =
      mfas_by_page
      |> Compiler.create_page_entry_files(
        ir_plt,
        mfa_sets,
        runtime_js_binding_modules,
        entry_file_opts
      )
      |> Enum.map(fn {entry_name, entry_file_path} ->
        {entry_name, entry_file_path, "page"}
      end)

    entry_files_info = [
      {"runtime", runtime_entry_file_path, "runtime"},
      {"runtime-errors", error_entry_file_path, "runtime-errors"}
      | page_entry_files_info
    ]

    {entry_files_info, opts}
  end,
  formatters: [
    Benchee.Formatters.Console,
    {Benchee.Formatters.Markdown,
     description: "Hologram.Compiler.bundle/2", file: Path.join(__DIR__, "README.md")}
  ],
  time: 10
)
