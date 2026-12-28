exported_locals_without_parens = [
  # Hologram.Component
  prop: 2,
  prop: 3,
  state: 2,
  state: 3,

  # Hologram.Entity
  allow: 1,
  allow: 2,
  attribute: 2,
  attribute: 3,
  derived: 3,
  derived: 4,
  relationship: 2,
  relationship: 3,
  role: 1,
  role: 2,
  unique: 1,
  unique: 2,

  # Hologram.ErrorPage
  status: 1,

  # Hologram.JS
  js_import: 1,
  js_import: 2,

  # Hologram.Middleware.Builder
  middleware: 1,
  middleware: 2,

  # Hologram.Migration
  add_attribute: 2,
  add_attribute: 3,
  add_enum_value: 2,
  add_enum_value: 3,
  add_relationship: 2,
  add_relationship: 3,
  add_role: 1,
  add_role: 2,
  add_unique: 1,
  add_unique: 2,
  create_entity_type: 1,
  create_role: 1,
  create_role: 2,
  delete_attribute: 1,
  delete_attribute: 2,
  delete_entity_type: 1,
  delete_entity_type: 2,
  delete_enum_value: 2,
  delete_relationship: 1,
  delete_relationship: 2,
  delete_role: 1,
  delete_unique: 1,
  rename_attribute: 2,
  rename_entity_type: 2,
  rename_enum_value: 3,
  rename_relationship: 2,
  rename_role: 2,
  reorder_enum_values: 2,
  resolve!: 1,
  resolve!: 2,
  set_user_entity_type: 1,
  update_attribute: 2,
  update_relationship: 2,
  update_role: 2,

  # Hologram.Page
  layout: 1,
  layout: 2,
  param: 2,
  param: 3,
  route: 1,

  # Hologram.Policy
  policy: 1
]

test_locals_without_parens = [
  assert_error: 3,
  use_module_stub: 1
]

# The inputs are patterns, not a list of files expanded here, because this file is also evaluated
# by a test and by the apps that import its rules, and listing the files is slow.
[
  excludes: [
    "test/elixir/support/fixtures/compiler/transformer/module_96.ex",
    "test/elixir/support/fixtures/compiler/transformer/module_101.ex"
  ],
  export: [locals_without_parens: exported_locals_without_parens],
  import_deps: [:phoenix],
  inputs: [
    "*.{ex,exs}",
    "benchmarks/elixir/**/*.{ex,exs}",
    "{config,lib,scripts}/**/*.{ex,exs}",
    "test/conformance/**/*.{ex,exs}",
    "test/elixir/**/*.{ex,exs}"
  ],
  locals_without_parens: exported_locals_without_parens ++ test_locals_without_parens
]
