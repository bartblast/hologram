defmodule Hologram.Compiler.Bytecode.Differential.FloatTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  @moduletag :tmp_dir

  setup_all do
    [prepared_other_modules: prepare_other_modules(elixir_modules(Float), main: Float)]
  end

  test "Float", %{prepared_other_modules: prepared_other_modules, tmp_dir: tmp_dir} do
    # The last digit of a power depends on the C library the BEAM runs on.
    only = Float.module_info(:exports) -- [pow: 2, module_info: 0, module_info: 1]

    assert_module_runs_like_beam(Float, tmp_dir,
      only: only,
      prepared_other_modules: prepared_other_modules
    )
  end
end
