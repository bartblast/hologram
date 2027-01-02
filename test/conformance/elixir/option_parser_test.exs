defmodule Hologram.Conformance.Elixir.OptionParserTest do
  use Hologram.Test.StdlibCase, async: false

  test "option_parser_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "option_parser_test"}, tmp_dir, [])
  end
end
