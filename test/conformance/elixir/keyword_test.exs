defmodule Hologram.Conformance.Elixir.KeywordTest do
  use Hologram.Test.StdlibCase, async: false

  test "keyword_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "keyword_test"}, tmp_dir, [])
  end
end
