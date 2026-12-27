defmodule Hologram.Conformance.Elixir.Kernel.StringTokenizerTest do
  use Hologram.Test.StdlibCase, async: false

  test "kernel/string_tokenizer_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/string_tokenizer_test"}, tmp_dir,
      failing: [
        {"evaluates code, which the client can't do yet (#2330)",
         [:"test script mixing allows legitimate script mixing"]}
      ]
    )
  end
end
