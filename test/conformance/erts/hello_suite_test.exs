defmodule Hologram.Conformance.ERTS.HelloSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "hello_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "hello_SUITE"}, tmp_dir,
      failing: [
        {"needs a source file, which the page doesn't have, and compiles it (#3298) and loads the " <>
           "code (#3297), which the client can't do yet", [:hello]}
      ]
    )
  end
end
