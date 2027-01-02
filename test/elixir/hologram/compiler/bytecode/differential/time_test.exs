defmodule Hologram.Compiler.Bytecode.Differential.TimeTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  @moduletag :tmp_dir

  setup_all do
    [prepared_other_modules: prepare_other_modules(elixir_modules(Time), main: Time)]
  end

  test "Time", %{prepared_other_modules: prepared_other_modules, tmp_dir: tmp_dir} do
    # The rest read the clock.
    only =
      Time.module_info(:exports) --
        [utc_now: 0, utc_now: 1, utc_now: 2, module_info: 0, module_info: 1]

    assert_module_runs_like_beam(Time, tmp_dir,
      only: only,
      prepared_other_modules: prepared_other_modules
    )
  end
end
