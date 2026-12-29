defmodule Hologram.Conformance.Elixir.Kernel.QuoteTest do
  use Hologram.Test.StdlibCase, async: false

  test "kernel/quote_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/quote_test"}, tmp_dir,
      failing: [
        {"evaluate code, which the client can't do yet (#2330)",
         [
           :"test expand aliases",
           :"test import inside nested quote",
           :"test splice on stab",
           :"test unquote call"
         ]},
        {"define a module, which waits for a message, and a case can't do that until it runs " <>
           "in its own process (#2996), and past that load the module's code, which the " <>
           "client can't do yet either (#2318)",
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
