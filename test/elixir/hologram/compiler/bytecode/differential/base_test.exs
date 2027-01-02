defmodule Hologram.Compiler.Bytecode.Differential.BaseTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  @moduletag :tmp_dir

  setup_all do
    [prepared_other_modules: prepare_other_modules(elixir_modules(Base), main: Base)]
  end

  test "Base", %{prepared_other_modules: prepared_other_modules, tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(Base, tmp_dir, prepared_other_modules: prepared_other_modules)
  end
end
