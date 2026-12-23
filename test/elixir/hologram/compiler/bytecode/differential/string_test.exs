defmodule Hologram.Compiler.Bytecode.Differential.StringTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  @moduletag :tmp_dir

  test "String", %{tmp_dir: tmp_dir} do
    # to_existing_atom/1 makes the atoms that don't exist yet on the client (#2571), and decoding its
    # results then makes them on the BEAM.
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
