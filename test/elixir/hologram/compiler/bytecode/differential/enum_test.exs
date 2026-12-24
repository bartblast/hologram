defmodule Hologram.Compiler.Bytecode.Differential.EnumTest do
  use Hologram.Test.BasicCase, async: true
  import Hologram.Test.Differential

  alias Hologram.Test.MadeFun

  @moduletag :tmp_dir

  setup_all do
    # The rest are random.
    functions =
      Enum.module_info(:exports) --
        [random: 1, shuffle: 1, take_random: 2, module_info: 0, module_info: 1]

    [first_half, second_half] = deal(Enum.sort(functions))

    [
      first_half: first_half,
      prepared_other_modules: prepare_other_modules(elixir_modules(Enum)),
      second_half: second_half
    ]
  end

  # In turns, so that functions next to each other by name, which often cost alike, are in both
  # halves.
  defp deal(functions) do
    [_first | rest] = functions

    [Enum.take_every(functions, 2), Enum.take_every(rest, 2)]
  end

  defp assert_enum_runs_like_beam(only, prepared_other_modules, tmp_dir) do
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
      prepared_other_modules: prepared_other_modules
    )
  end

  # The functions are split over two tests, since one test of them all can run past ExUnit's timeout
  # on a slow machine.

  test "Enum, first half of the functions", %{
    first_half: only,
    prepared_other_modules: prepared_other_modules,
    tmp_dir: tmp_dir
  } do
    assert_enum_runs_like_beam(only, prepared_other_modules, tmp_dir)
  end

  test "Enum, second half of the functions", %{
    prepared_other_modules: prepared_other_modules,
    second_half: only,
    tmp_dir: tmp_dir
  } do
    assert_enum_runs_like_beam(only, prepared_other_modules, tmp_dir)
  end
end
