alias Hologram.Benchmarks.Fixtures.Page1
alias Hologram.Commons.PLT
alias Hologram.Compiler
alias Hologram.Reflection

# Every module's IR is built here, so the measured function reads the IR of the modules it judges
# and builds none: the state of a compile that kept its IR PLT.
ir_plt = Compiler.build_ir_plt()

# It marks the modules that ask about an operation, and it is their functions that are read.
module_info_plt = Compiler.build_module_info_plt!(PLT.start(), nil)

# Listed outside the measured function because the compile task lists the entity types once, from
# its module info PLT, and passes the list down.
entity_types = Reflection.list_entities()

# What the compile task pays to judge the entity operations the project asks about, once per compile
# that derives the data layer: the vocabulary and the role names collected from every entity type,
# the asking modules read from the module info PLT, and the asks of each module's functions read from
# its IR.
#
# The two cases are the two scopes a compile judges. Every asking module is judged when nothing was
# kept or the vocabulary can have moved. After an edit that leaves the data model alone, only the
# edited modules are, and the page edited here asks nothing, so that case is the vocabulary and the
# listing of the asking modules alone.
#
# The fixtures have no asking module of their own: the asks are the framework's, from 3 modules.
Benchee.run(
  %{
    "every asking module" => fn ->
      Compiler.validate_operations!(entity_types, module_info_plt, ir_plt)
    end,
    "one edited page" => fn ->
      Compiler.validate_operations!(entity_types, module_info_plt, ir_plt, modules: [Page1])
    end
  },
  formatters: [
    Benchee.Formatters.Console,
    {Benchee.Formatters.Markdown,
     description: "Hologram.Compiler.validate_operations!/4",
     file: Path.join(__DIR__, "README.md")}
  ],
  time: 10
)
