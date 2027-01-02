defmodule Hologram.Conformance.Elixir.StreamTest do
  use Hologram.Test.StdlibCase, async: false

  test "stream_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "stream_test"}, tmp_dir, [])
  end
end
