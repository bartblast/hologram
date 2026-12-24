# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module22 do
  def next(state), do: Map.update!(state, :count, &(&1 + 1))
end
