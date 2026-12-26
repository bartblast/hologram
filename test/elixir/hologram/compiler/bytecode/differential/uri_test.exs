defmodule Hologram.Compiler.Bytecode.Differential.URITest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  @moduletag :tmp_dir

  test "URI", %{tmp_dir: tmp_dir} do
    # default_port/2 writes to the global config.
    only = URI.module_info(:exports) -- [default_port: 2, module_info: 0, module_info: 1]

    assert_module_runs_like_beam(URI, tmp_dir,
      args: %{{:decode, 1} => [[<<"ab", 1::4>>]]},
      only: only,
      other_modules: elixir_modules(URI)
    )
  end
end
