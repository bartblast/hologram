alias Hologram.Benchmarks.Fixtures.Page1
alias Hologram.Commons.PLT
alias Hologram.Compiler
alias Hologram.Compiler.CallGraph
alias Hologram.Reflection

Benchee.run(
  %{
    "build_page_js/5" => fn {mfas, ir_plt, encode_plt, mfa_sets, opts} ->
      Compiler.build_page_js(mfas, ir_plt, encode_plt, mfa_sets, opts)
    end
  },
  before_scenario: fn _input ->
    ir_plt = Compiler.build_ir_plt()
    call_graph = Compiler.build_bundle_call_graph!(ir_plt, Reflection.list_pages())

    # Must be computed before remove_manually_ported_mfas/1 strips the Task.await/1 vertex.
    async_mfas = CallGraph.list_async_mfas(call_graph)

    mfa_sets = %{
      async_mfas: async_mfas,
      copy_mfas: CallGraph.list_async_copy_mfas(call_graph, async_mfas),
      pausable_mfas: MapSet.new()
    }

    CallGraph.remove_manually_ported_mfas(call_graph)

    runtime_mfas = CallGraph.list_runtime_mfas(call_graph)
    call_graph_for_pages = CallGraph.remove_runtime_mfas!(call_graph, runtime_mfas)

    graph = CallGraph.get_graph(call_graph_for_pages)
    module_info_plt = CallGraph.module_info_plt(call_graph)
    mfas = CallGraph.list_page_mfas(graph, Page1, PLT.start(), module_info_plt)

    runtime_js_binding_modules =
      runtime_mfas
      |> Compiler.list_js_import_modules(ir_plt, module_info_plt)
      |> MapSet.new()

    opts = [
      erlang_info_plt: call_graph.erlang_info_plt,
      js_dir: Path.join([Reflection.root_dir(), "assets", "js"]),
      module_info_plt: module_info_plt,
      module_metadata: Compiler.build_module_metadata(module_info_plt),
      runtime_js_binding_modules: runtime_js_binding_modules
    ]

    {mfas, ir_plt, PLT.start(), mfa_sets, opts}
  end,
  before_each: fn {mfas, ir_plt, encode_plt, mfa_sets, opts} = input ->
    # A compile encodes the reachable functions of all pages before it renders any page, so every
    # iteration renders from an encode PLT filled for the page, and the encoding is left out of
    # the measurement (encode_reachable_functions_5 measures it).
    PLT.reset(encode_plt)

    Compiler.encode_reachable_functions(
      mfas,
      ir_plt,
      encode_plt,
      mfa_sets,
      opts[:module_info_plt]
    )

    input
  end,
  formatters: [
    Benchee.Formatters.Console,
    {Benchee.Formatters.Markdown,
     description: "Hologram.Compiler.build_page_js/5", file: Path.join(__DIR__, "README.md")}
  ],
  time: 10
)
