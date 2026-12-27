defmodule Hologram.Conformance.Elixir.Kernel.SpecialFormsTest do
  use Hologram.Test.StdlibCase, async: false

  # The same doctests have other numbers on Elixir 1.19.
  @failing_before_1_20 [
    {"receive messages, which needs pausable execution (#2304)",
     [
       :"doctest Kernel.SpecialForms.receive/1 (99)",
       :"doctest Kernel.SpecialForms.receive/1 (100)"
     ]}
  ]
  @failing_since_1_20 [
    {"receive messages, which needs pausable execution (#2304)",
     [
       :"doctest Kernel.SpecialForms.receive/1 (97)",
       :"doctest Kernel.SpecialForms.receive/1 (98)"
     ]}
  ]

  test "kernel/special_forms_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/special_forms_test"}, tmp_dir,
      failing:
        before_elixir("1.20.0", @failing_before_1_20) ++
          from_elixir("1.20.0", @failing_since_1_20)
    )
  end
end
