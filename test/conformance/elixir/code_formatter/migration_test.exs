defmodule Hologram.Conformance.Elixir.CodeFormatter.MigrationTest do
  use Hologram.Test.StdlibCase, async: false

  test "code_formatter/migration_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "code_formatter/migration_test"}, tmp_dir, [])
  end
end
