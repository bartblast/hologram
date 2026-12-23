defmodule Hologram.Compiler.Bytecode.Differential.NaiveDateTimeTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  @moduletag :tmp_dir

  test "NaiveDateTime", %{tmp_dir: tmp_dir} do
    # The rest read the clock.
    only =
      NaiveDateTime.module_info(:exports) --
        [local_now: 0, utc_now: 0, utc_now: 1, utc_now: 2, module_info: 0, module_info: 1]

    assert_runs_like_beam_in_both_compilers(NaiveDateTime, tmp_dir,
      ir: [
        # The client crashes on a call to a module that isn't an atom, in code the IR compiler makes
        # (#2800).
        except: [from_gregorian_seconds: 3]
      ],
      only: only,
      other_modules: elixir_modules(NaiveDateTime)
    )
  end
end
