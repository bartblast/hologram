# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Entity.Module64 do
  use Hologram.Entity

  import Hologram.Query, only: [take: 2]

  alias Hologram.Test.Fixtures.Entity.Module32
  alias Hologram.Test.Fixtures.Entity.Module33

  @limit 2

  relationship :channel, Module32, optional: true

  derived :latest, [Module33], fn channel ->
    query(
      channel.messages
      |> filter(position > 1)
      |> recent(^@limit)
    )
  end

  derived :skipped, [Module33], fn channel -> skip(channel.messages, 2) end

  allow :read

  def recent(messages, limit), do: take(messages, ^limit)

  def skip(messages, limit), do: take(messages, ^limit)
end
