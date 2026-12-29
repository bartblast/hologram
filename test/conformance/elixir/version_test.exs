defmodule Hologram.Conformance.Elixir.VersionTest do
  use Hologram.Test.StdlibCase, async: false

  test "version_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "version_test"}, tmp_dir,
      failing: [
        {"captures IO, which starts a process, and the client can't do that yet (#2304)",
         [:"test !="]}
      ]
    )
  end
end
