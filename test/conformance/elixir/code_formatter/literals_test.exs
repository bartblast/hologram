defmodule Hologram.Conformance.Elixir.CodeFormatter.LiteralsTest do
  use Hologram.Test.StdlibCase, async: false

  test "code_formatter/literals_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "code_formatter/literals_test"}, tmp_dir, [])
  end
end
