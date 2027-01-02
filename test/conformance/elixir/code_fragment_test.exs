defmodule Hologram.Conformance.Elixir.CodeFragmentTest do
  use Hologram.Test.StdlibCase, async: false

  test "code_fragment_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "code_fragment_test"}, tmp_dir, [])
  end
end
