defmodule Hologram.Conformance.Elixir.Module.Types.HelpersTest do
  use Hologram.Test.StdlibCase, async: false

  test "module/types/helpers_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "module/types/helpers_test"}, tmp_dir, [])
  end
end
