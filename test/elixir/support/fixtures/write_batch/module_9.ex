# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.WriteBatch.Module9 do
  use Hologram.Entity

  alias Hologram.Test.Fixtures.Entity.Module14
  alias Hologram.Test.Fixtures.WriteBatch.Module10

  attribute :city, :string, optional: true
  attribute :street, :string, max_length: 8

  relationship :author, Module14, optional: true
  relationship :trip, Module10, optional: true

  allow :read
  allow :create, when: author_id == nil or author_id == user_id()
  allow :update, only: [city, trip]
end
