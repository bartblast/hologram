alias Hologram.Compiler
alias Hologram.Compiler.CallGraph
alias Hologram.Reflection

Benchee.run(
  %{
    "server_callback_analysis_by_templatable/3" => fn {graph, templatables, module_info_plt} ->
      CallGraph.server_callback_analysis_by_templatable(graph, templatables, module_info_plt)
    end
  },
  before_scenario: fn _input ->
    pages = Reflection.list_pages()

    call_graph = Compiler.build_bundle_call_graph!(Compiler.build_ir_plt(), pages)

    shared_mfas = CallGraph.runtime_analysis(call_graph).shared_mfas
    call_graph_for_pages = CallGraph.remove_runtime_mfas!(call_graph, shared_mfas)

    graph = CallGraph.get_graph(call_graph_for_pages)
    templatables = pages ++ Reflection.list_components()

    {graph, templatables, CallGraph.module_info_plt(call_graph)}
  end,
  formatters: [
    Benchee.Formatters.Console,
    {Benchee.Formatters.Markdown,
     description: "Hologram.Compiler.CallGraph.server_callback_analysis_by_templatable/3",
     file: Path.join(__DIR__, "README.md")}
  ],
  time: 10
)
