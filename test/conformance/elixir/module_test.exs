defmodule Hologram.Conformance.Elixir.ModuleTest do
  use Hologram.Test.StdlibCase, async: false

  @failing [
    {"compares a path made when the test was compiled with one in the browser's current " <>
       "directory, which is another folder", [:"test @file sets __ENV__.file"]},
    {"define a module, which the client can't do yet (#3287)",
     [
       :"test @file raises when invalid",
       :"test @on_load",
       :"test compiles to core",
       :"test create",
       :"test create with aliases/var hygiene",
       :"test create with generated true does not emit warnings",
       :"test create with propagated tracers",
       :"test defines?",
       :"test definitions in",
       :"test defmodule",
       :"test defmodule with atom",
       :"test does not leak alias from Elixir root alias",
       :"test does not leak alias from atom",
       :"test does not leak alias from non-atom alias",
       :"test does not use ETS tables named after the module",
       :"test does not warn on captured underscored vars",
       :"test ensure function clauses are sorted (to avoid non-determinism in module vsn)",
       :"test executes on definition callback",
       :"test get_attribute/3 returns a list when the attribute is marked as `accumulate: true`",
       :"test get_attribute/3 returns the passed default if the attribute does not exist",
       :"test get_attribute/3 returns the value of the attribute if it exists",
       :"test get_attribute/3 returns the value of the attribute if persisted",
       :"test get_definition/2 and delete_definition/2",
       :"test get_last_attribute/3 returns the last set value when the attribute is marked as `accumulate: true`",
       :"test get_last_attribute/3 returns the passed default if the accumulate attribute has not yet been set",
       :"test get_last_attribute/3 returns the passed default if the non-accumulate attribute does not exist",
       :"test get_last_attribute/3 returns the value of the non-accumulate attribute if it exists",
       :"test has_attribute?/2 and attributes_in/2 returns false when attribute has been deleted",
       :"test has_attribute?/2 and attributes_in/2 returns false when attribute has not been defined",
       :"test has_attribute?/2 and attributes_in/2 returns true when attribute has been defined",
       :"test make_overridable/2 with invalid arguments",
       :"test may set overridable inside before_compile callback",
       :"test module attributes returns value",
       :"test no function in module body",
       :"test raises on write access attempts from __after_compile__/2",
       :"test supports @after_verify for inlined modules",
       :"test supports read access to module from __after_compile__/2",
       :"test uses the debug_info chunk",
       :"test uses the debug_info chunk even if debug_info is set to false",
       :"test uses the debug_info chunk when explicitly set to true"
     ]}
  ]

  test "module_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "module_test"}, tmp_dir,
      # "create with a reserved module name" starts to define a module, which calls the trace/2 of
      # this one on a module held in a variable, and a page doesn't bundle those on its own yet
      # (#1305).
      called: [:elixir_lexical],
      failing: @failing
    )
  end
end
