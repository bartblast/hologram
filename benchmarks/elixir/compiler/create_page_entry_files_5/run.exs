alias Hologram.Commons.FileUtils
alias Hologram.Commons.PLT
alias Hologram.Compiler
alias Hologram.Compiler.CallGraph
alias Hologram.Reflection

Benchee.run(
  %{
    "create_page_entry_files/5" => fn {mfas_by_page, ir_plt, mfa_sets, runtime_js_binding_modules,
                                       opts} ->
      Compiler.create_page_entry_files(
        mfas_by_page,
        ir_plt,
        mfa_sets,
        runtime_js_binding_modules,
        opts
      )
    end
  },
  before_scenario: fn _input ->
    ir_plt = Compiler.build_ir_plt()
    call_graph = Compiler.build_bundle_call_graph!(ir_plt, Reflection.list_pages())
    module_info_plt = CallGraph.module_info_plt(call_graph)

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

    call_graph_for_pages =
      CallGraph.remove_runtime_mfas!(call_graph, runtime_analysis.shared_mfas)

    mfas_by_page =
      Reflection.list_pages()
      |> Compiler.list_bundle_reach_by_page(call_graph_for_pages)
      |> Enum.map(fn {page_module, reach} -> {page_module, reach.mfas} end)

    runtime_js_binding_modules =
      runtime_analysis.eager_mfas
      |> Compiler.list_js_import_modules(ir_plt, module_info_plt)
      |> MapSet.new()

    opts = [
      compiled_erlang_plt: PLT.start(),
      erlang_info_plt: call_graph.erlang_info_plt,
      js_dir: Path.join([Reflection.root_dir(), "assets", "js"]),
      module_info_plt: module_info_plt,
      module_metadata: Compiler.build_module_metadata(module_info_plt),
      tmp_dir:
        Path.join([Reflection.tmp_dir(), "benchmarks", "compiler", "create_page_entry_files_5"])
    ]

    {mfas_by_page, ir_plt, mfa_sets, runtime_js_binding_modules, opts}
  end,
  before_each: fn {mfas_by_page, ir_plt, mfa_sets, runtime_js_binding_modules, opts} ->
    FileUtils.recreate_dir(opts[:tmp_dir])

    # Every iteration compiles the BEAM files anew, the way a compile does.
    PLT.reset(opts[:compiled_erlang_plt])

    {mfas_by_page, ir_plt, mfa_sets, runtime_js_binding_modules, opts}
  end,
  formatters: [
    Benchee.Formatters.Console,
    {Benchee.Formatters.Markdown,
     description: "Hologram.Compiler.create_page_entry_files/5",
     file: Path.join(__DIR__, "README.md")}
  ],
  time: 10
)
