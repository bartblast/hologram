defmodule Hologram.Conformance.Elixir.Inspect.AlgebraTest do
  use Hologram.Test.StdlibCase, async: false

  test "inspect/algebra_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "inspect/algebra_test"}, tmp_dir,
      failing: [
        {"prints with colors, which the client doesn't do yet (#3058)", [:"test color doc"]},
        {"sets a default inspect function for all values with default_inspect_fun/1, and the client's " <>
           "inspect ignores inspect functions (#2972)",
         [{Inspect.OptsTest, :"test default_inspect_fun"}]}
      ]
    )
  end
end
