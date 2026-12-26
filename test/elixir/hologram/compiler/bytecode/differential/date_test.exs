defmodule Hologram.Compiler.Bytecode.Differential.DateTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  @moduletag :tmp_dir

  test "Date", %{tmp_dir: tmp_dir} do
    # The rest read the clock.
    only =
      Date.module_info(:exports) -- [utc_today: 0, utc_today: 1, module_info: 0, module_info: 1]

    assert_module_runs_like_beam(Date, tmp_dir,
      # The error's text lists maps with several atom keys, which the BEAM and the client each number
      # in the order they first see them.
      known: %{{:range, 3} => "by design"},
      only: only,
      other_modules: elixir_modules(Date)
    )
  end
end
