defmodule Hologram.Conformance.Elixir.ProcessTest do
  use Hologram.Test.StdlibCase, async: false

  test "process_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "process_test"}, tmp_dir,
      failing: [
        {"asks for the priority of a process, which the client doesn't have yet (#2312)",
         [:"test info/2"]}
      ]
    )
  end
end
