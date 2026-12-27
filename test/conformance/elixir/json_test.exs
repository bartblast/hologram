defmodule Hologram.Conformance.Elixir.JSONTest do
  use Hologram.Test.StdlibCase, async: false

  test "json_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "json_test"}, tmp_dir, [])
  end
end
