# An implementation of the Inspect protocol that raises, throws or exits with the struct's reason.
defmodule Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module6 do
  defstruct [:kind, :nested, :reason]

  defimpl Inspect do
    @impl Inspect
    def inspect(%{kind: kind, reason: reason}, _opts), do: :erlang.raise(kind, reason, [])
  end
end
