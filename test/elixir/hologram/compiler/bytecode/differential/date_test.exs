defmodule Hologram.Compiler.Bytecode.Differential.DateTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  @moduletag :tmp_dir

  test "Date", %{tmp_dir: tmp_dir} do
    # The rest read the clock.
    only =
      Date.module_info(:exports) -- [utc_today: 0, utc_today: 1, module_info: 0, module_info: 1]

    assert_runs_like_beam_in_both_compilers(Date, tmp_dir,
      ir: [
        # The client crashes on a call to a module that isn't an atom, in code the IR compiler makes
        # (#2800).
        except: [from_gregorian_days: 2, new: 4]
      ],
      # The error's text lists maps with several atom keys, which the BEAM and the client each number
      # in the order they first see them.
      known: %{{:range, 3} => "by design"},
      only: only,
      other_modules: elixir_modules(Date)
    )
  end
end
