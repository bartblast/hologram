defmodule Hologram.Conformance.Elixir.Kernel.RaiseTest do
  use Hologram.Test.StdlibCase, async: false

  test "kernel/raise_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/raise_test"}, tmp_dir,
      failing: [
        {"defines a module, which waits for a message, and a case can't do that until it runs " <>
           "in its own process (#2996), and past that loads the module's code, which the client " <>
           "can't do yet either (#2318)",
         [:"test normalize badfun error when the function is gone"]},
        {"makes the path of its file relative to the current directory, which the browser " <>
           "doesn't have", [:"test raise preserves the stacktrace"]}
      ]
    )
  end
end
