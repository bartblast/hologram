defmodule Hologram.Conformance.Elixir.Kernel.ExpansionTest do
  use Hologram.Test.StdlibCase, async: false

  test "kernel/expansion_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/expansion_test"}, tmp_dir,
      # - Integer: "in guards with macros" looks up whether is_even/1 is a macro.
      # - Kernel.ExpansionTarget, Kernel.ExpansionTest: tests like "expands macros" expand code that
      #   calls the macros of these modules, by a name known only at run time.
      # - Kernel.ExpansionTest.User: "unknown key in structs" looks up the struct's fields through the
      #   name in the code it expands.
      # - List: the "does not share lexical scope between clauses" tests expand code that imports it,
      #   which reads the list of its functions.
      called: [
        Integer,
        Kernel.ExpansionTarget,
        Kernel.ExpansionTest,
        Kernel.ExpansionTest.User,
        List
      ]
    )
  end
end
