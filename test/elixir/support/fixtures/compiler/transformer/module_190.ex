# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.Transformer.Module190 do
  def test do
    for x <- [1, 2], into: %{}, do: {x, x}
    :ok
  end
end
