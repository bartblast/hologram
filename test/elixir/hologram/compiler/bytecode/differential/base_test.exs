defmodule Hologram.Compiler.Bytecode.Differential.BaseTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  @moduletag :tmp_dir

  test "Base", %{tmp_dir: tmp_dir} do
    # Until Elixir 1.20 the checks of a character have a guard that raises.
    ir_known =
      if Version.match?(System.version(), ">= 1.20.0"),
        do: %{},
        else:
          Map.new(
            [
              hex_valid32?: 2,
              url_valid64?: 2,
              valid16?: 1,
              valid16?: 2,
              valid32?: 2,
              valid64?: 2
            ],
            &{&1, "#1310"}
          )

    assert_runs_like_beam_in_both_compilers(Base, tmp_dir,
      ir: [known: ir_known],
      other_modules: elixir_modules(Base)
    )
  end
end
