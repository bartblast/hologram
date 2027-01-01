defmodule Hologram.Conformance.Elixir.Kernel.OverridableTest do
  use Hologram.Test.StdlibCase, async: false

  test "kernel/overridable_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/overridable_test"}, tmp_dir,
      failing: [
        {"define a module, which the client can't do yet (#3287)",
         [
           :"test overridable keeps function ordering",
           :"test overridable works with defaults",
           :"test overrides with behaviour"
         ]},
        {"evaluate code that defines a module, which the client can't do yet (#3287)",
         [
           :"test does not allow to override a function as a macro",
           :"test does not allow to override a macro as a function",
           :"test invalid super call",
           :"test invalid super call with different arity",
           :"test invalid super capture with different arity",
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
