defmodule Hologram.Conformance.Elixir.Kernel.SigilsTest do
  use Hologram.Test.StdlibCase, async: false

  test "kernel/sigils_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/sigils_test"}, tmp_dir,
      # A test expands the s and S sigils with Macro.expand/2, which calls their macros in Kernel by a
      # name known only at run time, which a page doesn't bundle on its own yet (#1288).
      called: [Kernel],
      failing: [
        {"evaluate code, which the client can't do yet (#2330)",
         [:"test sigil W", :"test sigil w"]}
      ]
    )
  end
end
