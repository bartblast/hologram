defmodule Hologram.Compiler.Bytecode.Differential.BaseTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  @moduletag :tmp_dir

  test "Base", %{tmp_dir: tmp_dir} do
    assert_module_runs_like_beam(Base, tmp_dir, other_modules: elixir_modules(Base))
  end
end
