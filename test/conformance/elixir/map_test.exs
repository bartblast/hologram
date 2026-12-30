defmodule Hologram.Conformance.Elixir.MapTest do
  use Hologram.Test.StdlibCase, async: false

  @failing [
    {"evaluate code that defines a module, which the client can't do yet (#2318), and which waits for " <>
       "a message first, and a case can't do that until it runs in its own process (#2996)",
     [
       :"test defstruct allows keys to be enforced",
       :"test defstruct can only be used once in a module",
       :"test defstruct raises on invalid enforce_keys"
     ]},
    {"sets a compiler option, which calls a process and waits for its answer, and a case " <>
       "can't do that until it runs in its own process (#2996), and past that defines " <>
       "modules, whose code the client can't load yet (#2318)",
     [:"test struct always expands context module"]},
    {"define a module, which waits for a message, and a case can't do that until it runs " <>
       "in its own process (#2996), and past that load the module's code, which the client " <>
       "can't do yet either (#2318)",
     [:"test structs when using dynamic modules", :"test structs with bitstring defaults"]}
  ]

  test "map_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "map_test"}, tmp_dir, failing: @failing)
  end
end
