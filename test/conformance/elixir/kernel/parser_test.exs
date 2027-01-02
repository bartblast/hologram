defmodule Hologram.Conformance.Elixir.Kernel.ParserTest do
  use Hologram.Test.StdlibCase, async: false

  test "kernel/parser_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/parser_test"}, tmp_dir, [])
  end
end
