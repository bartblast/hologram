# credo:disable-for-this-file Credo.Check.Consistency.ExceptionNames

# An exception with no implementation of the Inspect protocol, with the fields out of alphabetical order.
defmodule Hologram.Test.Fixtures.ExJsConsistency.Elixir.Inspect.Any.Module1 do
  defexception [:c, :a]

  @impl Exception
  def message(_exception), do: "my message"
end
