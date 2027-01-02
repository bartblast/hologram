defmodule Hologram.Compiler.Bytecode.Differential.NaiveDateTimeTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  @moduletag :tmp_dir

  setup_all do
    [
      prepared_other_modules:
        prepare_other_modules(elixir_modules(NaiveDateTime), main: NaiveDateTime)
    ]
  end

  test "NaiveDateTime", %{prepared_other_modules: prepared_other_modules, tmp_dir: tmp_dir} do
    # The rest read the clock.
    only =
      NaiveDateTime.module_info(:exports) --
        [local_now: 0, utc_now: 0, utc_now: 1, utc_now: 2, module_info: 0, module_info: 1]

    assert_module_runs_like_beam(NaiveDateTime, tmp_dir,
      only: only,
      prepared_other_modules: prepared_other_modules
    )
  end
end
