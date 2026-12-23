defmodule Hologram.Compiler.Bytecode.Differential.FloatTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  @moduletag :tmp_dir

  test "Float", %{tmp_dir: tmp_dir} do
    # The last digit of a power depends on the C library the BEAM runs on.
    only = Float.module_info(:exports) -- [pow: 2, module_info: 0, module_info: 1]

    assert_runs_like_beam_in_both_compilers(Float, tmp_dir,
      only: only,
      other_modules: elixir_modules(Float)
    )
  end
end
