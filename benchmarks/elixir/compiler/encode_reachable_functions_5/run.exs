alias Hologram.Commons.PLT
alias Hologram.Compiler
alias Hologram.Compiler.CallGraph
alias Hologram.Reflection

Benchee.run(
  %{
    "encode_reachable_functions/5" => fn {mfas, ir_plt, encode_plt, mfa_sets, module_info_plt} ->
      Compiler.encode_reachable_functions(mfas, ir_plt, encode_plt, mfa_sets, module_info_plt)
    end
  },
  before_scenario: fn _input ->
    ir_plt = Compiler.build_ir_plt()
    page_modules = Reflection.list_pages()
    call_graph = Compiler.build_bundle_call_graph!(ir_plt, page_modules)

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
    analyses = PLT.start()

    # The MFAs of every page, repeats included, the way the page entry files hand them over.
    mfas =
      Enum.flat_map(page_modules, fn page_module ->
        CallGraph.list_page_mfas(graph, page_module, analyses, module_info_plt)
      end)

    {mfas, ir_plt, PLT.start(), mfa_sets, module_info_plt}
  end,
  before_each: fn {_mfas, _ir_plt, encode_plt, _mfa_sets, _module_info_plt} = input ->
    # Every iteration starts from an empty encode PLT, the way a compile does.
    PLT.reset(encode_plt)

    input
  end,
  formatters: [
    Benchee.Formatters.Console,
    {Benchee.Formatters.Markdown,
     description: "Hologram.Compiler.encode_reachable_functions/5",
     file: Path.join(__DIR__, "README.md")}
  ],
  time: 10
)
