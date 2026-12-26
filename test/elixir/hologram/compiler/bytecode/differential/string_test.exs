defmodule Hologram.Compiler.Bytecode.Differential.StringTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  @moduletag :tmp_dir

  test "String", %{tmp_dir: tmp_dir} do
    # What to_existing_atom/1 returns for a generated name depends on the atoms made before, which in
    # this VM are also those of the other tests. The consistency tests of :erlang cover it.
    only = String.module_info(:exports) -- [to_existing_atom: 1, module_info: 0, module_info: 1]

    # Regex asks :re for its errors since Elixir 1.20.5.
    known =
      if Version.match?(System.version(), ">= 1.20.5"),
        do: %{{:count, 2} => "#2821"},
        else: %{}

    assert_runs_like_beam_in_both_compilers(String, tmp_dir,
      args: %{
        {:count, 2} => [["", %Regex{re_pattern: ~c")="}]],
        {:valid?, 1} => [[<<1::4>>]]
      },
      ir: [known: %{{:valid?, 1} => "#2812"}],
      known: known,
      only: only,
      other_modules: elixir_modules(String)
    )
  end
end
