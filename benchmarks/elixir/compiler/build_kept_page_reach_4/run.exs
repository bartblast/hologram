alias Hologram.Compiler
alias Hologram.Compiler.CallGraph
alias Hologram.Reflection

# What the compile task pays to fold each page's reach into what the data layer keeps of it: the
# modules the page reaches, whether it or a component among them reads the session user, whether it
# checks permissions, the atoms its app functions spell and the queries they write in one piece,
# each function read once from the IR PLT built beforehand. A cold compile pays it for every page.
# A compile that derives the data layer pays it only for the pages whose reach the edit can have
# moved, which it walks again (see the list_reach_by_page_2 benchmark for the walk).
#
# The fixtures give it 110 pages.
Benchee.run(
  %{
    "build_kept_page_reach/4" => fn {listed_reach, permission_checking_pages, module_info_plt,
                                     ir_plt} ->
      Compiler.build_kept_page_reach(
        listed_reach,
        permission_checking_pages,
        module_info_plt,
        ir_plt
      )
    end
  },
  before_scenario: fn _input ->
    ir_plt = Compiler.build_ir_plt()
    page_modules = Reflection.list_pages()
    call_graph = Compiler.build_bundle_call_graph!(ir_plt, page_modules)
    module_info_plt = CallGraph.module_info_plt(call_graph)

    # Kept for the permission checks: they are manually ported, so the graph the reach below is
    # listed on no longer holds the vertices to ask about.
    unsplit_call_graph = CallGraph.clone(call_graph)

    CallGraph.remove_manually_ported_mfas(call_graph)

    # Listed with the runtime's MFAs still in the graph, as the compile task lists it: a
    # component reached through a runtime MFA is still one the page can reach.
    listed_reach = Compiler.list_reach_by_page(page_modules, call_graph)

    permission_checking_pages =
      Compiler.pages_checking_permissions(listed_reach, unsplit_call_graph)

    {listed_reach, permission_checking_pages, module_info_plt, ir_plt}
  end,
  formatters: [
    Benchee.Formatters.Console,
    {Benchee.Formatters.Markdown,
     description: "Hologram.Compiler.build_kept_page_reach/4",
     file: Path.join(__DIR__, "README.md")}
  ],
  time: 10
)
