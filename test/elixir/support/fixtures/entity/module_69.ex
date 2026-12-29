# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Entity.Module69 do
  use Hologram.Entity

  alias Hologram.Test.Fixtures.Compiler.QueryExtractor.Module155
  alias Hologram.Test.Fixtures.Entity.Module32
  alias Hologram.Test.Fixtures.Entity.Module33

  relationship :channel, Module32, optional: true

  derived :recent, [Module33], fn channel -> Module155.recent(channel) end

  derived :recent_through_capture, [Module33], fn channel ->
    Module155.recent_through_capture(channel)
  end

  allow :read
end
