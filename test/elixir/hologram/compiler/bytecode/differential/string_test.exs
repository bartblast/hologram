defmodule Hologram.Compiler.Bytecode.Differential.StringTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  @moduletag :tmp_dir

  test "String", %{tmp_dir: tmp_dir} do
    # What to_existing_atom/1 returns for a generated name depends on the atoms made before, which in
    # this VM are also those of the other tests. The consistency tests of :erlang cover it.
    only = String.module_info(:exports) -- [to_existing_atom: 1, module_info: 0, module_info: 1]

    assert_module_runs_like_beam(String, tmp_dir,
      args: %{
        {:count, 2} => [["", %Regex{re_pattern: ~c")="}]],
        {:valid?, 1} => [[<<1::4>>]]
      },
      only: only,
      other_modules: elixir_modules(String)
    )
  end
end
