defmodule Hologram.Compiler.Bytecode.Differential.ListTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  @moduletag :tmp_dir

  setup_all do
    [prepared_other_modules: prepare_other_modules(elixir_modules(List), main: List)]
  end

  test "List", %{prepared_other_modules: prepared_other_modules, tmp_dir: tmp_dir} do
    # What to_existing_atom/1 returns for a generated name depends on the atoms made before, which in
    # this VM are also those of the other tests. The consistency tests of :erlang cover it.
    only = List.module_info(:exports) -- [to_existing_atom: 1, module_info: 0, module_info: 1]

    assert_module_runs_like_beam(List, tmp_dir,
      args: %{
        {:improper?, 1} => [[[1 | 2]]],
        {:to_integer, 2} => [[[831_843], 17]]
      },
      # The BEAM looks only at the low byte of a character.
      known: %{{:to_integer, 2} => "by design"},
      only: only,
      prepared_other_modules: prepared_other_modules
    )
  end
end
