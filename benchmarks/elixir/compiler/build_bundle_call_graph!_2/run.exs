alias Hologram.Commons.PLT
alias Hologram.Compiler
alias Hologram.Compiler.CallGraph
alias Hologram.Reflection

# Every module's IR is built here, so the measured function reads the module infos and the BEAM
# files, and builds the graph, but builds no IR.
Benchee.run(
  %{
    "build_bundle_call_graph!/2" => fn {ir_plt, page_modules} ->
      Compiler.build_bundle_call_graph!(ir_plt, page_modules)
    end
  },
  before_scenario: fn _input ->
    {Compiler.build_ir_plt(), Reflection.list_pages()}
  end,
  after_each: fn call_graph ->
    PLT.stop(call_graph.erlang_info_plt)
    PLT.stop(call_graph.module_info_plt)
    CallGraph.stop(call_graph)
  end,
  formatters: [
    Benchee.Formatters.Console,
    {Benchee.Formatters.Markdown,
     description: "Hologram.Compiler.build_bundle_call_graph!/2",
     file: Path.join(__DIR__, "README.md")}
  ],
  time: 10
)
