defmodule Hologram.Conformance.Elixir.CollectableTest do
  use Hologram.Test.StdlibCase, async: false

  test "collectable_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "collectable_test"}, tmp_dir, [])
  end
end
