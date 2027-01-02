defmodule Hologram.Conformance.Elixir.CodeFormatter.CommentsTest do
  use Hologram.Test.StdlibCase, async: false

  test "code_formatter/comments_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "code_formatter/comments_test"}, tmp_dir, [])
  end
end
