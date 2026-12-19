# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.ExJsConsistency.Elixir.Protocol.UndefinedError.Module5 do
  defstruct []

  defimpl Inspect do
    def inspect(_struct, _opts), do: "line 1\n\n  line 3"
  end
end
