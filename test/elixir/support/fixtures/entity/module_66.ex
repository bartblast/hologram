# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Entity.Module66 do
  use Hologram.Entity

  attribute :code, :string, length: 3
  attribute :handle, :string, min_length: 2
  attribute :note, :string, optional: true
  attribute :suffix, :string, min_length: 0
  attribute :title, :string

  allow :read
end
