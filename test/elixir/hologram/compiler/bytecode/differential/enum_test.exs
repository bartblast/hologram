defmodule Hologram.Compiler.Bytecode.Differential.EnumTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  alias Hologram.Test.MadeFun

  @moduletag :tmp_dir

  test "Enum", %{tmp_dir: tmp_dir} do
    # The rest are random.
    only =
      Enum.module_info(:exports) --
        [random: 1, shuffle: 1, take_random: 2, module_info: 0, module_info: 1]

    assert_runs_like_beam_in_both_compilers(Enum, tmp_dir,
      args: %{
        {:group_by, 2} => [[["a", "bc", "d"], MadeFun.build(1, {{:value, 1}, {:value, 2}})]],
        {:into, 2} => [[[a: 1, b: 2], %{}], [%{a: 1}, []]],
        {:into, 3} => [[[1, 2], [], MadeFun.build(1, {:args})]],
        {:map_reduce, 3} => [[[1], 0, 19]]
      },
      # The BEAM runs a loop the Erlang compiler inlined, which doesn't check the function first.
      ir: [known: %{{:map_reduce, 3} => "by design"}],
      only: only,
      other_modules: elixir_modules(Enum)
    )
  end
end
