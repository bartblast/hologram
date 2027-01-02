defmodule Hologram.Conformance.Elixir.MacroTest do
  use Hologram.Test.StdlibCase, async: false

  test "macro_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "macro_test"}, tmp_dir,
      # - Macro.ExternalTest, MacroTest: the "expand_once/2" and "expand/2" tests expand code that
      #   calls the macros of these modules, by a name known only at run time.
      # - MacroTest.EscapedStruct: the "escape struct with custom __escape__" tests call its
      #   __escape__/1 on a module held in a variable, and a page doesn't bundle those on its own
      #   yet (#1305).
      # - :elixir_quote: "escape/2 with splicing" evaluates escaped code, which calls its
      #   tail_list/3.
      called: [Macro.ExternalTest, MacroTest, MacroTest.EscapedStruct, :elixir_quote],
      failing: [
        {"define a module, which the client can't do yet (#3287)",
         [
           :"test escape/2 escape raises within structs fields",
           :"test struct_info!/2 expands structs multiple levels deep"
         ]}
      ]
    )
  end
end
