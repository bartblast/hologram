%Doctor.Config{
  exception_moduledoc_required: true,
  # False positives are reported for these modules:
  ignore_modules: [
    Hologram.Component,
    # Doctor counts the defs a quote block builds as the module's own - here the function each
    # derived field's body is hoisted into, and __derived__/0, which go into a component's module.
    Hologram.Component.Derived,
    Hologram.Entity,
    Hologram.ErrorPage,
    Hologram.JS,
    Hologram.Layout,
    Hologram.Middleware,
    Hologram.Middleware.Builder,
    # Counts __hologram_migration__/0, which __before_compile__ generates into each migration
    # module, as Hologram.Migration's own def - the reason Hologram.Policy is on this list.
    Hologram.Migration,
    # Reads the macros named def it defines, which a migration imports in place of Kernel's, as a
    # def of a function.
    Hologram.Migration.FieldAccess.Definitions,
    Hologram.Page,
    # Doctor harvests a generated function's @doc and @spec from a __using__ block only, while
    # counting every def it finds in the file - and __declarations__/0 is generated in
    # __before_compile__. Same reason Hologram.Entity is on this list.
    Hologram.Policy
  ],
  ignore_paths: [~r(^benchmarks/*), ~r(^test/*)],
  min_module_doc_coverage: 100,
  min_module_spec_coverage: 100,
  min_overall_doc_coverage: 100,
  min_overall_moduledoc_coverage: 0,
  min_overall_spec_coverage: 100,
  struct_type_spec_required: true
}
