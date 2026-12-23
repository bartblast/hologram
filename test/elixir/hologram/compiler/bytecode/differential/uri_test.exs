defmodule Hologram.Compiler.Bytecode.Differential.URITest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  @moduletag :tmp_dir

  test "URI", %{tmp_dir: tmp_dir} do
    # default_port/2 writes to the global config.
    only = URI.module_info(:exports) -- [default_port: 2, module_info: 0, module_info: 1]

    assert_runs_like_beam_in_both_compilers(URI, tmp_dir,
      args: %{{:decode, 1} => [[<<"ab", 1::4>>]]},
      # The BEAM gives the error the args the loop started with, the client the ones it got to.
      ir: [known: %{{:decode, 1} => "by design"}],
      only: only,
      other_modules: elixir_modules(URI)
    )
  end
end
