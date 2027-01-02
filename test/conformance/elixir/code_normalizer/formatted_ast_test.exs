defmodule Hologram.Conformance.Elixir.CodeNormalizer.FormattedASTTest do
  use Hologram.Test.StdlibCase, async: false

  test "code_normalizer/formatted_ast_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "code_normalizer/formatted_ast_test"}, tmp_dir, [])
  end
end
