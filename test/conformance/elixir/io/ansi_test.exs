defmodule Hologram.Conformance.Elixir.IO.ANSITest do
  use Hologram.Test.StdlibCase, async: false

  test "io/ansi_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "io/ansi_test"}, tmp_dir, [])
  end
end
