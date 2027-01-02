defmodule Hologram.Conformance.Elixir.CodeIdentifierTest do
  use Hologram.Test.StdlibCase, async: false

  test "code_identifier_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "code_identifier_test"}, tmp_dir, [])
  end
end
