# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.QueryChains.Module13 do
  # A macro whose query lands in the modules calling it.

  use Hologram.DB

  alias Hologram.Test.Fixtures.Entity.Module2

  defmacro quoted do
    quote do
      Module2
      |> filter(b == 1)
      |> take(3)
    end
  end
end
