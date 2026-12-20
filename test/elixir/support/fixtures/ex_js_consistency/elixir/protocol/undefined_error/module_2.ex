# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.ExJsConsistency.Elixir.Protocol.UndefinedError.Module2 do
  # The compiler asks every protocol module for its functions.
  def __protocol__(:functions), do: []
  def __protocol__(:impls), do: {:consolidated, []}
end
