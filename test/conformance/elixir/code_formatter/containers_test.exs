defmodule Hologram.Conformance.Elixir.CodeFormatter.ContainersTest do
  use Hologram.Test.StdlibCase, async: false

  test "code_formatter/containers_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "code_formatter/containers_test"}, tmp_dir, [])
  end
end
