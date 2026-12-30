alias Hologram.Commons.FileUtils
alias Hologram.Commons.PLT
alias Hologram.Compiler
alias Hologram.Compiler.CallGraph
alias Hologram.Reflection

Benchee.run(
  %{
    "create_runtime_entry_file/5" => fn {runtime_mfas, ir_plt, mfa_sets, app_versions, opts} ->
      Compiler.create_runtime_entry_file(
        runtime_mfas,
        ir_plt,
        mfa_sets,
        app_versions,
        opts
      )
    end
  },
  before_scenario: fn _input ->
    ir_plt = Compiler.build_ir_plt()
    call_graph = Compiler.build_bundle_call_graph!(ir_plt, Reflection.list_pages())
    module_info_plt = CallGraph.module_info_plt(call_graph)
    async_mfas = CallGraph.list_async_mfas(call_graph)

    mfa_sets = %{
      async_mfas: async_mfas,
      copy_mfas: CallGraph.list_async_copy_mfas(call_graph, async_mfas),
      pausable_mfas: MapSet.new(),
      server_only_mfas: CallGraph.server_only_mfas(call_graph)
    }

    runtime_mfas = CallGraph.list_runtime_mfas(call_graph)
    app_versions = Compiler.build_app_versions(call_graph)

    opts = [
      compiled_erlang_plt: PLT.start(),
      erlang_info_plt: call_graph.erlang_info_plt,
      js_dir: Path.join([Reflection.root_dir(), "assets", "js"]),
      module_info_plt: module_info_plt,
      module_metadata: Compiler.build_module_metadata(module_info_plt),
      subsystems: [:data_layer, :dev_tools],
      tmp_dir:
        Path.join([Reflection.tmp_dir(), "benchmarks", "compiler", "create_runtime_entry_file_5"])
    ]

    {runtime_mfas, ir_plt, mfa_sets, app_versions, opts}
  end,
  before_each: fn {runtime_mfas, ir_plt, mfa_sets, app_versions, opts} ->
    FileUtils.recreate_dir(opts[:tmp_dir])

    # Every iteration compiles the BEAM files anew, the way a compile does.
    PLT.reset(opts[:compiled_erlang_plt])

    {runtime_mfas, ir_plt, mfa_sets, app_versions, opts}
  end,
  formatters: [
    Benchee.Formatters.Console,
    {Benchee.Formatters.Markdown,
     description: "Hologram.Compiler.create_runtime_entry_file/5",
     file: Path.join(__DIR__, "README.md")}
  ],
  time: 10
)
