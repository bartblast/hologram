# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.LibraryIR.Module4 do
  def run(arg), do: other(arg)

  defp other(arg), do: {:ok, arg}
end
