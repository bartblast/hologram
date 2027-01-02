defmodule Hologram.Compiler.Bytecode.Differential.URITest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  @moduletag :tmp_dir

  setup_all do
    [prepared_other_modules: prepare_other_modules(elixir_modules(URI), main: URI)]
  end

  test "URI", %{prepared_other_modules: prepared_other_modules, tmp_dir: tmp_dir} do
    # URLs with a scheme and no port, which get the scheme's default one.
    portless = [["https://example.com/a?b=1#c"], ["ftp://h/x"], ["unknown://h/x"]]

    schemes = ["ftp", "sftp", "tftp", "http", "https", "ldap", "ws", "wss", "unknown"]

    # default_port/2 writes to the global config.
    only = URI.module_info(:exports) -- [default_port: 2, module_info: 0, module_info: 1]

    assert_module_runs_like_beam(URI, tmp_dir,
      args: %{
        {:decode, 1} => [[<<"ab", 1::4>>]],
        {:default_port, 1} => Enum.map(schemes, &[&1]),
        {:new, 1} => portless,
        {:new!, 1} => portless,
        {:parse, 1} => portless
      },
      only: only,
      prepared_other_modules: prepared_other_modules
    )
  end
end
