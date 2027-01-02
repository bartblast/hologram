defmodule Hologram.Conformance.Elixir.CodeFormatter.IntegrationTest do
  use Hologram.Test.StdlibCase, async: false

  test "code_formatter/integration_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "code_formatter/integration_test"}, tmp_dir, [])
  end
end
