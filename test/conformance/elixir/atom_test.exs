defmodule Hologram.Conformance.Elixir.AtomTest do
  use Hologram.Test.StdlibCase, async: false

  test "atom_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "atom_test"}, tmp_dir, [])
  end
end
