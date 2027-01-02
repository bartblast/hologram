defmodule Hologram.Conformance.ERTS.ModuleInfoSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "module_info_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "module_info_SUITE"}, tmp_dir,
      failing: [
        {"reads the module's BEAM file, which the browser doesn't have, and past that wants the " <>
           "compiler options, which the client leaves out on purpose", [:info]},
        {"needs a source file, which the page doesn't have, and compiles it (#3298) and loads the " <>
           "code (#3297), which the client can't do yet", [:deleted]}
      ]
    )
  end
end
