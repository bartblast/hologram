defmodule Hologram.Conformance.ERTS.HelloSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "hello_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "hello_SUITE"}, tmp_dir,
      failing: [
        {"reads a source file (#1532), compiles it and loads the code (#2330), which " <>
           "the client can't do yet", [:hello]}
      ]
    )
  end
end
