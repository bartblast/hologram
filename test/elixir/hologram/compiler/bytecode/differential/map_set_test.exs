defmodule Hologram.Compiler.Bytecode.Differential.MapSetTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  @moduletag :tmp_dir

  test "MapSet", %{tmp_dir: tmp_dir} do
    assert_runs_like_beam_in_both_compilers(MapSet, tmp_dir,
      other_modules: elixir_modules(MapSet)
    )
  end
end
