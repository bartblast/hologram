defmodule Hologram.Conformance.Elixir.MapTest do
  use Hologram.Test.StdlibCase, async: false

  @failing [
    {"evaluate code that defines a module, which the client can't do yet (#3287)",
     [
       :"test defstruct allows keys to be enforced",
       :"test defstruct can only be used once in a module",
       :"test defstruct raises on invalid enforce_keys"
     ]},
    {"define a module, which the client can't do yet (#3287)",
     [
       :"test struct always expands context module",
       :"test structs when using dynamic modules",
       :"test structs with bitstring defaults"
     ]}
  ]

  test "map_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "map_test"}, tmp_dir, failing: @failing)
  end
end
