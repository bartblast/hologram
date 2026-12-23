defmodule Hologram.Compiler.Bytecode.Differential.MapTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  @moduletag :tmp_dir

  test "Map", %{tmp_dir: tmp_dir} do
    assert_runs_like_beam_in_both_compilers(Map, tmp_dir, other_modules: elixir_modules(Map))
  end
end
