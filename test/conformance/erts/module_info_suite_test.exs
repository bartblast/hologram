defmodule Hologram.Conformance.ERTS.ModuleInfoSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "module_info_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "module_info_SUITE"}, tmp_dir,
      failing: [
        {"asks the code server, which the client doesn't have (#2318), for the module's BEAM file, " <>
           "and past that wants the compiler options, which the client leaves out on purpose",
         [:info]},
        {"compiles code at runtime, and the client doesn't have the compiler", [:deleted]}
      ]
    )
  end
end
