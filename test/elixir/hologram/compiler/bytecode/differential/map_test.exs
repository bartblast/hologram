defmodule Hologram.Compiler.Bytecode.Differential.MapTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  @moduletag :tmp_dir

  setup_all do
    [prepared_other_modules: prepare_other_modules(elixir_modules(Map), main: Map)]
  end

  test "Map", %{prepared_other_modules: prepared_other_modules, tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(Map, tmp_dir, prepared_other_modules: prepared_other_modules)
  end
end
