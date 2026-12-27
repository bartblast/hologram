defmodule Hologram.Conformance.Elixir.MapTest do
  use Hologram.Test.StdlibCase, async: false

  @failing [
    {"evaluate code, which the client can't do yet (#2330), and the code defines a module, " <>
       "which it can't do yet either (#2318)",
     [
       :"test defstruct allows keys to be enforced",
       :"test defstruct can only be used once in a module",
       :"test defstruct raises on invalid enforce_keys"
     ]},
    {"sets a compiler option, which calls a process the client doesn't have (#2304), and past " <>
       "that defines modules, whose code it can't load yet either (#2318)",
     [:"test struct always expands context module"]},
    {"define a module, which starts a process, and the client can't do that yet (#2304), and " <>
       "past that load the module's code, which it can't do yet either (#2318)",
     [:"test structs when using dynamic modules", :"test structs with bitstring defaults"]}
  ]

  # The test file of Elixir 1.19 doesn't have this test.
  @failing_since_1_20 [
    {"sends messages to itself, which needs pausable execution (#2304)",
     [:"test put/3 evaluation order"]}
  ]

  test "map_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "map_test"}, tmp_dir,
      failing: @failing ++ from_elixir("1.20.0", @failing_since_1_20)
    )
  end
end
