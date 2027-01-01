defmodule Hologram.Conformance.Elixir.Kernel.QuoteTest do
  use Hologram.Test.StdlibCase, async: false

  test "kernel/quote_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/quote_test"}, tmp_dir,
      failing: [
        {"define a module, which the client can't do yet (#3287)",
         [
           :"test nested bind quoted",
           :"test nested quoted",
           :"test splice on definition"
         ]},
        {"make the path of their file relative to the current directory, which the browser " <>
           "doesn't have", [:"test inside function error", :"test outside function error"]}
      ]
    )
  end
end
