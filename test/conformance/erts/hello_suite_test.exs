defmodule Hologram.Conformance.ERTS.HelloSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "hello_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "hello_SUITE"}, tmp_dir,
      failing: [
        {"waits for a message, which a case can't do until it runs in its own process (#2996), " <>
           "and past that needs a source file, which the page doesn't have, and compiles it and " <>
           "loads the code, which the client can't do yet (#2330)", [:hello]}
      ]
    )
  end
end
