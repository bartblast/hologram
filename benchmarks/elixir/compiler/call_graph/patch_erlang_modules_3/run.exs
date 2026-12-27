alias Hologram.Commons.PLT
alias Hologram.Commons.TaskUtils
alias Hologram.Compiler
alias Hologram.Compiler.CallGraph
alias Hologram.Compiler.CompiledErlang
alias Hologram.Reflection

# The call graph holds every module but the added ones, and the infos of the changed modules are
# read here, so that only the rebuild is timed.
prepare = fn {modules, ir_plt, module_info_plt}, added_modules, edited_modules ->
  call_graph =
    CallGraph.start(
      erlang_info_plt: PLT.start(),
      erlang_js_dir: Path.join([Reflection.root_dir(), "assets", "js", "erlang"]),
      module_info_plt: module_info_plt
    )

  Compiler.build_graph_modules!(call_graph, ir_plt, modules -- added_modules)

  changed_modules = added_modules ++ edited_modules
  consolidated_beams = CompiledErlang.consolidated_beams(changed_modules)

  infos =
    changed_modules
    |> TaskUtils.map_concurrently(
      &{&1, CompiledErlang.info(&1, call_graph.erlang_js_dir, consolidated_beams)}
    )
    |> Map.new()

  {call_graph, ir_plt, infos}
end

patch = fn {call_graph, ir_plt, infos} ->
  CallGraph.patch_erlang_modules(call_graph, ir_plt, infos)
end

Benchee.run(
  %{
    "1 module added" =>
      {patch,
       before_scenario: fn {modules, _ir_plt, _module_info_plt} = input ->
         prepare.(input, Enum.take(modules, 1), [])
       end},
    "1 module edited" =>
      {patch,
       before_scenario: fn {modules, _ir_plt, _module_info_plt} = input ->
         prepare.(input, [], Enum.take(modules, 1))
       end},
    "100% modules added" =>
      {patch,
       before_scenario: fn {modules, _ir_plt, _module_info_plt} = input ->
         prepare.(input, modules, [])
       end},
    "100% modules edited" =>
      {patch,
       before_scenario: fn {modules, _ir_plt, _module_info_plt} = input ->
         prepare.(input, [], modules)
       end}
  },
  before_scenario: fn _input ->
    ir_plt = Compiler.build_ir_plt()
    modules = Reflection.list_elixir_modules()
    module_info_plt = Compiler.build_module_info_plt!(PLT.start(), nil)

    {modules, ir_plt, module_info_plt}
  end,
  before_each: fn {call_graph, ir_plt, infos} ->
    {CallGraph.clone(call_graph), ir_plt, infos}
  end,
  after_each: fn call_graph ->
    CallGraph.stop(call_graph)
  end,
  formatters: [
    Benchee.Formatters.Console,
    {Benchee.Formatters.Markdown,
     description: "Hologram.Compiler.CallGraph.patch_erlang_modules/3",
     file: Path.join(__DIR__, "README.md")}
  ],
  time: 10
)
