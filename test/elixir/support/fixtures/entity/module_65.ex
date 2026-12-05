# credo:disable-for-this-file Credo.Check.Readability.Specs
# An attribute of each kind the oplog records in its own way: an enum, a server-only one, one with
# derived companion columns and one left unset, beside a to-one reference.
defmodule Hologram.Test.Fixtures.Entity.Module65 do
  use Hologram.Entity

  attribute :note, :string, optional: true
  attribute :secret, :string, server_only: true
  attribute :status, :enum, values: [:draft, :paid, :sent]
  attribute :title, :string

  relationship :parent, __MODULE__, optional: true
end
