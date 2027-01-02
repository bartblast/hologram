defmodule Hologram.Conformance.Elixir.Registry.DuplicateTest do
  use Hologram.Test.StdlibCase, async: false

  test "registry/duplicate_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "registry/duplicate_test"}, tmp_dir,
      # Registry: a name given as a via tuple is looked up through the module in the tuple.
      called: [Registry]
    )
  end
end
