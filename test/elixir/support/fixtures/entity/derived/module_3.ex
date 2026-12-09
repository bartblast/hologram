# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Entity.Derived.Module3 do
  # Query builders derived fields import, one named like a query stage but building with another, so
  # the definition tells which of the two was called.

  import Hologram.Query, only: [skip: 2, sort: 2]

  def latest(messages, amount) do
    messages
    |> sort(position: :desc)
    |> skip(^amount)
  end

  def take(messages, amount), do: skip(messages, ^amount)
end
