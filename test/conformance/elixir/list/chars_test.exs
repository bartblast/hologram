defmodule Hologram.Conformance.Elixir.List.CharsTest do
  use Hologram.Test.StdlibCase, async: false

  test "list/chars_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "list/chars_test"}, tmp_dir, [])
  end
end
