defmodule Hologram.Conformance.Elixir.Kernel.GuardTest do
  use Hologram.Test.StdlibCase, async: false

  test "kernel/guard_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/guard_test"}, tmp_dir,
      # The "defguard(p) expansion" tests expand the guards of the test module with Macro.expand/2,
      # which calls them by a name known only at run time.
      called: [Kernel.GuardTest],
      failing: [
        {"define a module, which waits for a message, and a case can't do that until it runs " <>
           "in its own process (#2996), and past that load the module's code, which the " <>
           "client can't do yet either (#2318)",
         [
           :"test defguard(p) usage defguard defines a guard from inside another macro",
           :"test defguard(p) usage does not allow multiple guard clauses",
           :"test defguard(p) usage doesn't allow matching in args",
           :"test defguard(p) usage requires a proper macro name"
         ]},
        {"defines modules, which waits for a message, and a case can't do that until it runs " <>
           "in its own process (#2996), and past that calls ExUnit's capture server, which " <>
           "the page doesn't start, and loads the modules' code, which the client can't do " <>
           "yet either (#2318)",
         [:"test defguard(p) compilation fails on expressions not allowed in guards"]},
        {"call ExUnit's capture server, which the page doesn't start, and past that define " <>
           "modules, which the client can't do yet (#2318)",
         [
           :"test defguard(p) compilation refuses to compile nonsensical code",
           :"test defguard(p) usage defguardp defines private guards that work inside and outside guard clauses",
           :"test defguard(p) usage does not accept a block",
           :"test defguard(p) usage handles overriding appropriately"
         ]}
      ]
    )
  end
end
