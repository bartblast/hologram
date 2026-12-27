defmodule Hologram.Conformance.ERTS.ModuleInfoSuiteTest do
  use Hologram.Test.StdlibCase, async: false

  test "module_info_SUITE", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:erts, "module_info_SUITE"}, tmp_dir,
      failing: [
        {"asks for a module's info with module_info/0,1 or erlang:get_module_info/1,2, which " <>
           "the client doesn't have yet (#2973)", [:exports, :functions, :info, :native, :nifs]},
        {"compiles code at runtime, and the client doesn't have the compiler", [:deleted]}
      ]
    )
  end
end
