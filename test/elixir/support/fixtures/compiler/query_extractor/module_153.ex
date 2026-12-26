# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.QueryExtractor.Module153 do
  # Stands for a module whose query builder Module151 calls.

  import Hologram.Query

  def take_first(messages, values, function) do
    count =
      values
      |> Enum.map(function)
      |> hd()

    take(messages, ^count)
  end
end
