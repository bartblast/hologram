defmodule Hologram.Conformance.Elixir.CodeFormatter.CallsTest do
  use Hologram.Test.StdlibCase, async: false

  test "code_formatter/calls_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "code_formatter/calls_test"}, tmp_dir, [])
  end
end
