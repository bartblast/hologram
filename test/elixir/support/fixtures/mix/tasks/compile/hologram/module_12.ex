defmodule Hologram.Test.Fixtures.Mix.Tasks.Compile.Hologram.Module12 do
  use Hologram.Entity

  @derive {Inspect, optional: [:token]}

  attribute :label, :string
  attribute :token, :string, default: "token-default", server_only: true

  allow :read
end
