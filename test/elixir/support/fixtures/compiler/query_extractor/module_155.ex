# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.QueryExtractor.Module155 do
  # Query builders whose bound comes from a function run for real, called or captured, which calls
  # another module.

  import Hologram.Query

  alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module156

  def recent(channel), do: take(channel.messages, ^Module156.size())

  def recent_through_capture(channel) do
    sizes = Enum.map([:recent], &Module156.size_for/1)

    take(channel.messages, ^hd(sizes))
  end
end
