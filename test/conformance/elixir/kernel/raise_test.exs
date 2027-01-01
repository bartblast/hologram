defmodule Hologram.Conformance.Elixir.Kernel.RaiseTest do
  use Hologram.Test.StdlibCase, async: false

  test "kernel/raise_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/raise_test"}, tmp_dir,
      failing: [
        {"defines a module, which the client can't do yet (#3287), and it expects a fun " <>
           "of a purged module to raise, while on the client the fun keeps working on " <>
           "purpose", [:"test normalize badfun error when the function is gone"]},
        {"makes the path of its file relative to the current directory, which the browser " <>
           "doesn't have", [:"test raise preserves the stacktrace"]}
      ]
    )
  end
end
