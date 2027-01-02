defmodule Hologram.Conformance.Elixir.VersionTest do
  use Hologram.Test.StdlibCase, async: false

  test "version_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "version_test"}, tmp_dir, [])
  end
end
