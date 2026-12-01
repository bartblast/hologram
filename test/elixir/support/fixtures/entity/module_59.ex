# credo:disable-for-this-file Credo.Check.Readability.Specs
# A key holds the server-only default, so a second row with the same label is refused over a value
# nobody gave.
defmodule Hologram.Test.Fixtures.Entity.Module59 do
  use Hologram.Entity

  attribute :label, :string
  attribute :token, :string, default: "token-default", server_only: true

  unique [label, token]
end
