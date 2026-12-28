# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.QueryChains.Module14 do
  # A query written by another module's macro.

  import Hologram.Test.Fixtures.Compiler.QueryChains.Module13

  def read, do: quoted()
end
