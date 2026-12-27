defmodule Hologram.Conformance.Elixir.Kernel.RaiseTest do
  use Hologram.Test.StdlibCase, async: false

  test "kernel/raise_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/raise_test"}, tmp_dir,
      failing: [
        {"defines a module, which starts a process, and the client can't do that yet (#2304), and " <>
           "past that loads the module's code, which it can't do yet either (#2318)",
         [:"test normalize badfun error when the function is gone"]},
        {"its message shows a long list that inspect breaks into lines, which the client doesn't " <>
           "do yet (#1055)", [:"test normalize badmatch error"]},
        {"makes the path of its file relative to the current directory, which the browser " <>
           "doesn't have", [:"test raise preserves the stacktrace"]}
      ]
    )
  end
end
