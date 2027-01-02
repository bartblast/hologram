defmodule Hologram.Conformance.Elixir.CodeFormatter.OperatorsTest do
  use Hologram.Test.StdlibCase, async: false

  test "code_formatter/operators_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "code_formatter/operators_test"}, tmp_dir, [])
  end
end
