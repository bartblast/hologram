# An implementation of the Inspect protocol that gives the struct's result as it is, also when it isn't
# a document, or "hex" with options that print the next integers in hex.
defmodule Hologram.Test.Fixtures.ExJsConsistency.Interpreter.Module5 do
  defstruct [:result]

  defimpl Inspect do
    @impl Inspect
    def inspect(%{result: :hex}, opts), do: {"hex", %{opts | base: :hex}}

    def inspect(%{result: result}, _opts), do: result
  end
end
