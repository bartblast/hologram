alias Hologram.Compiler
alias Hologram.Compiler.CallGraph
alias Hologram.Reflection

# What the compile task pays to render the statement the data model bundle sets the client's data
# layer constants with, once per compile that derives the data layer: the model of the entity
# types the client holds, the prop params and the data model digest.
#
# The sync constants carry the data model digest, nil for a project with no data model at all, so
# the function lists no module and derives no digest: the number is the rendering alone.
#
# The fixtures give it a model of 11 entity types, the ones the 10 pages with a query reach, and
# the prop params of two components. The statement is 4,593 bytes.
Benchee.run(
  %{
    "build_sync_constants_js/1" => fn sync_constants ->
      Compiler.build_sync_constants_js(sync_constants)
    end
  },
  before_scenario: fn _input ->
    ir_plt = Compiler.build_ir_plt()
    call_graph = Compiler.build_call_graph(ir_plt)
    module_info_plt = CallGraph.module_info_plt(call_graph)
    page_modules = Reflection.list_pages()

    # Asked before remove_manually_ported_mfas/1: the permission checks are manually ported, so
    # the graph the reach below is listed on no longer holds the vertices to ask about.
    permission_checking_pages =
      page_modules
      |> Compiler.list_reach_by_page(call_graph)
      |> Compiler.pages_checking_permissions()

    CallGraph.remove_manually_ported_mfas(call_graph)

    # Listed with the runtime's MFAs still in the graph, as the compile task lists it: a
    # component reached through a runtime MFA is still one the page can reach.
    reach_by_page =
      page_modules
      |> Compiler.list_reach_by_page(call_graph)
      |> Compiler.build_kept_page_reach(permission_checking_pages, module_info_plt, ir_plt)

    # The suite declares no migration.
    Compiler.build_sync_constants(reach_by_page, module_info_plt, [])
  end,
  formatters: [
    Benchee.Formatters.Console,
    {Benchee.Formatters.Markdown,
     description: "Hologram.Compiler.build_sync_constants_js/1",
     file: Path.join(__DIR__, "README.md")}
  ],
  time: 10
)
