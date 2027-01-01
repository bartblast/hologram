defmodule Hologram.Conformance.Elixir.URITest do
  use Hologram.Test.StdlibCase, async: false

  test "uri_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "uri_test"}, tmp_dir, [])
  end
end
