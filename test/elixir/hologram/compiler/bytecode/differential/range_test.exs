defmodule Hologram.Compiler.Bytecode.Differential.RangeTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  @moduletag :tmp_dir

  test "Range", %{tmp_dir: tmp_dir} do
    assert_runs_like_beam_in_both_compilers(Range, tmp_dir, other_modules: elixir_modules(Range))
  end
end
