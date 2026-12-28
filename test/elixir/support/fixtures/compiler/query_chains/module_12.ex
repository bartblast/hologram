# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.QueryChains.Module12 do
  # Macros building their queries themselves, so the modules calling them hold only what was built.

  use Hologram.DB

  alias Hologram.Test.Fixtures.Entity.Module2

  # The private macro below builds its query while this module compiles.
  Code.ensure_compiled!(Module2)

  defmacro escaped do
    Module2
    |> sort(b)
    |> take(5)
    |> Macro.escape()
  end

  defmacrop private_escaped(_opts) when true do
    Module2
    |> filter(a == true)
    |> count()
    |> Macro.escape()
  end

  def entity, do: private_escaped([]).entity
end
