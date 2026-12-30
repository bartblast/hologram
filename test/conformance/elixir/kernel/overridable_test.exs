defmodule Hologram.Conformance.Elixir.Kernel.OverridableTest do
  use Hologram.Test.StdlibCase, async: false

  test "kernel/overridable_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/overridable_test"}, tmp_dir,
      failing: [
        {"define a module, which waits for a message, and a case can't do that until it runs " <>
           "in its own process (#2996), and past that load the module's code, which the " <>
           "client can't do yet either (#2318)",
         [
           :"test overridable keeps function ordering",
           :"test overridable works with defaults",
           :"test overrides with behaviour"
         ]},
        {"call ExUnit's capture server, which the page doesn't start, and past that evaluate " <>
           "code that defines a module (#2318), which the client can't do yet",
         [
           :"test does not allow to override a function as a macro",
           :"test does not allow to override a macro as a function",
           :"test invalid super call",
           :"test invalid super call with different arity",
           :"test invalid super capture with different arity"
         ]},
        {"evaluate code that defines a module, which the client can't do yet (#2318), and which waits " <>
           "for a message first, and a case can't do that until it runs in its own process (#2996)",
         [
           :"test atom which is not a module can't be passed as argument to defoverridable",
           :"test module with no callbacks can't be passed as argument to defoverridable",
           :"test module without @behaviour can't be passed as argument to defoverridable",
           :"test undefined functions can't be marked as overridable",
           :"test undefined module can't be passed as argument to defoverridable"
         ]}
      ]
    )
  end
end
