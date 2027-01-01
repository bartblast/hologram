defmodule Hologram.Conformance.Elixir.Kernel.SpecialFormsTest do
  use Hologram.Test.StdlibCase, async: false

  test "kernel/special_forms_test.exs", %{tmp_dir: tmp_dir} do
    assert_suite_passes({:elixir, "kernel/special_forms_test"}, tmp_dir, [])
  end
end
