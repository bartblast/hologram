defmodule Hologram.Conformance.Elixir.Module.Types.DescrTest do
  use Hologram.Test.StdlibCase, async: false

  test "module/types/descr_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "module/types/descr_test"}, tmp_dir,
      # The "to_quoted" tests print the types of these structs, which looks up their fields through the
      # module's name in the type. Nothing else calls the two modules.
      called: [Decimal, NoFieldsStruct]
    )
  end
end
